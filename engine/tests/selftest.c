// selftest - checks the engine's parts without a model file.
//
//   selftest [SCRATCH_FILE]
//
// Every kernel table this processor can run must agree with the plain C one
// on made-up weights, bit for bit (the table without fused multiply-add to
// rounding). The half-precision conversions, exp, the thread pool, the model
// file reader and the mel front end are checked against definitions written
// out here. Exits nonzero on the first failure.
#include "../include/ore.h"
#include "../include/ore_speaker.h"
#include "../src/ore_gguf.h"
#include "../src/ore_internal.h"
#include "../src/ore_kernels.h"
#include "../src/ore_mel.h"
#include "../src/ore_threads.h"

#include <stdio.h>
#include <stdlib.h>
#include <time.h>

static int failures = 0;

#define CHECK(cond, ...)                 \
    do {                                 \
        if (!(cond)) {                   \
            printf("FAILED: " __VA_ARGS__); \
            printf("\n");                \
            ++failures;                  \
        }                                \
    } while (0)

static uint32_t rng = 0x9e3779b9u;
static uint32_t rnd_u32(void) {
    rng = rng * 1664525u + 1013904223u;
    return rng >> 8;
}
static float rnd_f(void) {
    float s = 0;
    for (int i = 0; i < 4; ++i) s += (float) rnd_u32() * (1.0f / 16777216.0f);
    return (s - 2.0f) * 1.7f;
}

// ---- half precision -------------------------------------------------------------

static void test_half(void) {
    int bad = 0;
    for (uint32_t h = 0; h < 65536; ++h) {
        const float    f    = ore_f16_to_f32((uint16_t) h);
        const uint32_t ex   = (h >> 10) & 31, man = h & 1023;
        const double   sign = (h & 0x8000) ? -1.0 : 1.0;
        if (ex == 31) {
            if (man == 0) bad += !(isinf(f) && (f < 0) == (sign < 0));
            else bad += !isnan(f);
            continue;
        }
        const double want = ex == 0 ? sign * ldexp((double) man, -24) : sign * ldexp(1.0 + man / 1024.0, (int) ex - 15);
        bad += (double) f != want;
        bad += ore_f32_to_f16(f) != (uint16_t) h;
    }
    CHECK(bad == 0, "half precision: %d of 65536 values convert wrongly", bad);
    // Rounding to nearest even on the way down.
    CHECK(ore_f32_to_f16(1.0f + 1.0f / 2048.0f) == 0x3c00, "half precision: a tie does not round to even");
    CHECK(ore_f32_to_f16(1.0f + 3.0f / 2048.0f) == 0x3c02, "half precision: a tie does not round to even (odd)");
    CHECK(ore_f32_to_f16(1e9f) == 0x7c00, "half precision: overflow is not infinity");
}

// ---- a * b + c, rounded once --------------------------------------------------------

static float float_of(uint32_t bits) {
    float f;
    memcpy(&f, &bits, 4);
    return f;
}

// Against the C library's, which is exact and on many processors slow.
static void test_fused(void) {
    // A sum that falls just beside the middle between two floats, so that
    // rounding it to a double first loses on which side: up, down, negative, and
    // among the smallest floats.
    static const float hard[][4] = {
        { 0x1.000002p+0f, 0x1.000002p-24f, 1.0f, 0x1.000002p+0f },
        { 0x1.fffffep-1f, 0x1p-24f, 1.0f, 1.0f },
        { -0x1.000002p+0f, 0x1.000002p-24f, -1.0f, -0x1.000002p+0f },
        { 0x1p-100f, 0x1p-100f, 0x1p-149f, 0x1p-149f },
        { 0x1.000002p-75f, 0x1.000002p-75f, 0x1p-126f, 0x1.000002p-126f },
        { 0x1.fffffep+127f, 2.0f, -0x1.fffffep+127f, 0x1.fffffep+127f },
        { 3.0f, 5.0f, -15.0f, 0.0f },
    };
    int bad = 0;
    for (size_t i = 0; i < sizeof(hard) / sizeof(hard[0]); ++i) {
        bad += ore_fmaf(hard[i][0], hard[i][1], hard[i][2]) != hard[i][3];
    }
    CHECK(bad == 0, "fused: %d of the hard cases are rounded wrongly", bad);
    bad = 0;
    for (int i = 0; i < 2000000; ++i) {
        uint32_t a = (rnd_u32() << 16) ^ rnd_u32(), b = (rnd_u32() << 16) ^ rnd_u32(), c = (rnd_u32() << 16) ^ rnd_u32();
        if (i & 1) {
            // Of about the same size, which most random ones are not.
            a = (a & 0x80ffffffu) | 0x3f000000u;
            b = (b & 0x80fff000u) | 0x3f000000u;
            c = (c & 0x87ffffffu) | 0x38000000u;
        }
        const float x = float_of(a), y = float_of(b), z = float_of(c);
        const float want = fmaf(x, y, z), got = ore_fmaf(x, y, z);
        bad += memcmp(&want, &got, 4) != 0 && !(isnan(want) && isnan(got));
    }
    CHECK(bad == 0, "fused: %d results differ from the C library's", bad);
}

// ---- exp --------------------------------------------------------------------------

static void test_exp(void) {
    double worst = 0;
    for (int i = -8700; i <= 8800; ++i) {
        const float  x    = (float) i * 0.01f;
        const double want = exp((double) x), got = (double) ore_expf(x);
        const double rel  = fabs(got - want) / want;
        if (rel > worst) worst = rel;
    }
    CHECK(worst < 2e-7, "exp: relative error %.3g", worst);
    CHECK(ore_expf(-200.0f) == 0.0f && isinf(ore_expf(200.0f)), "exp: the ends are not 0 and infinity");
}

// ---- kernels ----------------------------------------------------------------------

static int same(const ore_kernels * k, const float * a, const float * b, size_t n) {
    if (strcmp(k->name, "sse") != 0) return memcmp(a, b, n * sizeof(float)) == 0;
    double maxd = 0, maxv = 0;  // no fused multiply-add: equal to rounding
    for (size_t i = 0; i < n; ++i) {
        const double d = fabs((double) a[i] - (double) b[i]), v = fabs((double) a[i]);
        if (d > maxd) maxd = d;
        if (v > maxv) maxv = v;
    }
    return maxd <= 1e-4 * (maxv > 1.0 ? maxv : 1.0);
}

static void test_kernels(const ore_kernels * k) {
    const ore_kernels * ref = &ore_kernels_generic;
    enum { NIN = 512, NOUT = 7 };
    const int frames[] = { 1, 5, 16, 17, 37 };
    // Made-up weights in each storage format.
    uint8_t * q4 = (uint8_t *) ore_alloc((size_t) NOUT * (NIN / 256) * ORE_Q4K_BYTES);
    uint8_t * q8 = (uint8_t *) ore_alloc((size_t) NOUT * (NIN / 32) * ORE_Q80_BYTES);
    uint16_t * wh = (uint16_t *) ore_alloc(sizeof(uint16_t) * NOUT * NIN);
    float *    wf = (float *) ore_alloc(sizeof(float) * NOUT * NIN);
    for (int b = 0; b < NOUT * (NIN / 256); ++b) {
        uint8_t *      blk = q4 + (size_t) b * ORE_Q4K_BYTES;
        const uint16_t d = ore_f32_to_f16(0.001f + (float) (rnd_u32() & 255) * 1e-5f);
        const uint16_t m = ore_f32_to_f16(0.002f + (float) (rnd_u32() & 255) * 1e-5f);
        memcpy(blk, &d, 2);
        memcpy(blk + 2, &m, 2);
        for (int i = 4; i < ORE_Q4K_BYTES; ++i) blk[i] = (uint8_t) rnd_u32();
    }
    for (int b = 0; b < NOUT * (NIN / 32); ++b) {
        uint8_t *      blk = q8 + (size_t) b * ORE_Q80_BYTES;
        const uint16_t d   = ore_f32_to_f16(0.003f + (float) (rnd_u32() & 255) * 1e-5f);
        memcpy(blk, &d, 2);
        for (int i = 2; i < ORE_Q80_BYTES; ++i) blk[i] = (uint8_t) rnd_u32();
    }
    for (int i = 0; i < NOUT * NIN; ++i) {
        wf[i] = rnd_f() * 0.1f;
        wh[i] = ore_f32_to_f16(wf[i]);
    }
    for (size_t fi = 0; fi < sizeof(frames) / sizeof(frames[0]); ++fi) {
        const int T   = frames[fi];
        const int ntb = ore_frame_blocks(T);
        float *   x   = (float *) ore_alloc(sizeof(float) * (size_t) T * NIN);
        float *   yr  = (float *) ore_alloc(sizeof(float) * (size_t) T * NOUT);
        float *   yk  = (float *) ore_alloc(sizeof(float) * (size_t) T * NOUT);
        float *   xp  = (float *) ore_alloc(sizeof(float) * (size_t) ntb * NIN * ORE_FB);
        float *   scr = (float *) ore_alloc(sizeof(float) * 6 * NIN);
        for (int i = 0; i < T * NIN; ++i) x[i] = rnd_f();
        if (T > 2) memset(x + NIN, 0, sizeof(float) * 256);  // a block of zeros has scale 0

        for (int which = 0; which < 4; ++which) {
            const char * what = which == 0 ? "Q4_K" : which == 1 ? "Q8_0" : which == 2 ? "F16" : "F32";
            for (int pass = 0; pass < 2; ++pass) {
                const ore_kernels * kk  = pass ? k : ref;
                float *             out = pass ? yk : yr;
                if (which < 2) {
                    ore_qact a = { 0 };
                    CHECK(ore_qact_reserve(&a, T, NIN, which == 0 ? 256 : 32), "out of memory");
                    if (which == 0) {
                        kk->quantize_q8k(x, NIN, 0, ntb, &a);
                        // an odd row range, as the threads would split it
                        kk->gemm_q4k(q4, NIN, 0, 3, &a, out, NOUT);
                        kk->gemm_q4k(q4, NIN, 3, NOUT, &a, out, NOUT);
                    } else {
                        kk->quantize_q80(x, NIN, 0, ntb, &a);
                        kk->gemm_q80(q8, NIN, 0, 3, &a, out, NOUT);
                        kk->gemm_q80(q8, NIN, 3, NOUT, &a, out, NOUT);
                    }
                    ore_qact_free(&a);
                } else {
                    ore_pack16(x, NIN, T, NIN, 0, ntb, xp);
                    kk->gemm_f32(which == 2 ? (const void *) wh : (const void *) wf, which == 2, NIN, NIN, 0, NOUT, xp,
                                 T, out, NOUT, scr);
                }
            }
            CHECK(same(k, yr, yk, (size_t) T * NOUT), "%s: %s product differs from the reference at %d frames", k->name,
                  what, T);
        }
        ore_free(x);
        ore_free(yr);
        ore_free(yk);
        ore_free(xp);
        ore_free(scr);
    }
    // The element-wise steps.
    enum { N = 1024 };
    float * x  = (float *) ore_alloc(sizeof(float) * N * 12);
    float * r  = (float *) ore_alloc(sizeof(float) * N * 5);
    float * o  = (float *) ore_alloc(sizeof(float) * N * 5);
    memset(r, 0, sizeof(float) * N * 5);
    memset(o, 0, sizeof(float) * N * 5);
    float * gm = x + N * 9, *bt = x + N * 10, *sc = x + N * 11;
    for (int i = 0; i < N * 12; ++i) x[i] = rnd_f() * 3.0f;
    x[5] = 200.0f;  // exp's overflow and underflow branches
    x[6] = -200.0f;
    x[7] = 100.0f;
    const float * taps[9];
    for (int j = 0; j < 9; ++j) taps[j] = (j == 0 || j == 8) ? NULL : x + (size_t) j * N;
    for (int pass = 0; pass < 2; ++pass) {
        const ore_kernels * kk  = pass ? k : ref;
        float *             out = pass ? o : r;
        kk->layer_norm(x, out, N, gm, bt, 1e-5f);
        kk->layer_norm(x + N, out + N - 13, 13, gm, bt, 1e-5f);  // overwrites the tail: a short vector
        memcpy(out + N, x, sizeof(float) * N);
        kk->silu(out + N, N - 1);
        kk->glu(x, x + N, out + 2 * N, N - 3);
        memcpy(out + 3 * N, x + 2 * N, sizeof(float) * 137);
        kk->softmax(out + 3 * N, 137);
        kk->dwconv_bn_silu(taps, x, 9, 509, sc, bt, out + 3 * N + 160);
        kk->dwconv_bias(taps, x + N, 9, 131, bt, out + 3 * N + 700);
        kk->gemv_f32(x, 11, 77, x + 3 * N, out + 4 * N);       // a ragged shape
        kk->gemv_f32(x, 9, 96, x + 4 * N, out + 4 * N + 32);   // whole sixteens
        kk->gemv_f32(x, 1, 640, x + 5 * N, out + 4 * N + 64);  // one row
        {
            int8_t xq[NIN];
            float  xd[NIN / 32];
            for (int b = 0; b < NIN / 32; ++b) {
                xd[b] = 0.01f * (float) (b + 1);
                // quantize_vec_q80 clamps activations to [-127, 127] so x86
                // _mm256_sign_epi8(x, w) never negates INT8_MIN (-128).
                for (int j = 0; j < 32; ++j) xq[b * 32 + j] = (int8_t) (((b * 7 + j * 13) % 255) - 127);
            }
            kk->gemv_q80(q8, NOUT, NIN, xq, xd, out + 4 * N + 80);
        }
    }
    CHECK(same(k, r, o, (size_t) N * 5), "%s: an element-wise step differs from the reference", k->name);
    // Bit-parity verification of fused multi-vector gemv_q80_nvec (n_vec = 1..5, ragged row counts)
    // against single-vector scalar reference gemv_q80.
    {
        int8_t        xqs[5][NIN];
        float         xds[5][NIN / 32];
        const int8_t * xqp[5];
        const float *  xdp[5];
        for (int vi = 0; vi < 5; ++vi) {
            xqp[vi] = xqs[vi];
            xdp[vi] = xds[vi];
            for (int b = 0; b < NIN / 32; ++b) {
                xds[vi][b] = 0.007f * (float) (b + 1 + vi * 3);
                for (int j = 0; j < 32; ++j) {
                    xqs[vi][b * 32 + j] = (int8_t) (((b * 11 + j * 17 + vi * 31) % 255) - 127);
                }
            }
        }
        const int test_rows[] = { 1, 3, 5, NOUT };
        float     y_ref[5][NOUT];
        float     y_got[5][NOUT];
        float *   yp[5] = { y_got[0], y_got[1], y_got[2], y_got[3], y_got[4] };
        for (int vi = 0; vi < 5; ++vi) ref->gemv_q80(q8, NOUT, NIN, xqp[vi], xdp[vi], y_ref[vi]);
        for (size_t ri = 0; ri < sizeof(test_rows) / sizeof(test_rows[0]); ++ri) {
            const int nr = test_rows[ri];
            for (int nv = 1; nv <= 5; ++nv) {
                memset(y_got, 0, sizeof(y_got));
                k->gemv_q80_nvec(q8, nr, NIN, nv, xqp, xdp, yp);
                for (int vi = 0; vi < nv; ++vi) {
                    CHECK(same(k, y_ref[vi], y_got[vi], (size_t) nr),
                          "%s: gemv_q80_nvec(rows=%d, n_vec=%d, vi=%d) differs from gemv_q80", k->name, nr, nv, vi);
                }
            }
        }
    }
    float sum = 0;
    for (int i = 0; i < 137; ++i) sum += r[3 * N + i];
    CHECK(fabsf(sum - 1.0f) < 1e-5f, "softmax does not sum to one (%g)", (double) sum);
    // The same bits as the plain loop, without fused multiply-add too: at the
    // edge of what counts, with nothing or too much in it, and with as much that
    // the order of adding matters.
    {
        enum { WIDE = 8193 };
        const struct { int n; float at0, at1, last, rest; } rows[] = {
            { 1, 3.0f, 0, 0, 0 },
            { 37, 0.0f, -14.0f, -13.99f, -14.01f },
            { 37, 1.0f, NAN, NAN, 1.0f },
            { 32, NAN, 1.0f, 1.0f, 1.0f },
            { 37, -INFINITY, -INFINITY, -INFINITY, -INFINITY },
            { 37, 1.0f, INFINITY, 2.0f, 3.0f },
            { 37, -3.4e38f, 3.4e38f, 0.0f, -3.4e38f },
            { WIDE, 0.0f, -8.27915478f, -0.3f, -13.99f },
            { WIDE, 0.0f, -5.98635054f, 0.0f, -0.0137f },
        };
        float * v = (float *) ore_alloc(sizeof(float) * WIDE);
        for (size_t t = 0; t < sizeof(rows) / sizeof(rows[0]) + 64; ++t) {
            int n = 1 + (int) t * 131 % 300;
            if (t < sizeof(rows) / sizeof(rows[0])) {
                n = rows[t].n;
                for (int i = 0; i < n; ++i) v[i] = i < n / 4 ? rows[t].at0 : rows[t].rest;
                v[0] = rows[t].at0;
                if (n > 2) v[n / 2] = rows[t].at1, v[n - 1] = rows[t].last;
            } else {
                if (t % 4 == 0) n = WIDE;
                for (int i = 0; i < n; ++i) v[i] = rnd_f() * (float) (1 << t % 5);
            }
            const float want = ref->log_sum_exp(v, n), got = k->log_sum_exp(v, n);
            CHECK(memcmp(&want, &got, sizeof(float)) == 0 || (isnan(want) && isnan(got)),
                  "%s: log_sum_exp row %d differs (%.9g, not %.9g)", k->name, (int) t, (double) got, (double) want);
        }
        ore_free(v);
    }
    ore_free(x);
    ore_free(r);
    ore_free(o);
    ore_free(q4);
    ore_free(q8);
    ore_free(wh);
    ore_free(wf);
}

// ---- threads ----------------------------------------------------------------------

typedef struct {
    int * hits;
    int   n;
} hit_ctx;
static void job_hit(void * v, int b, int e, int thread) {
    hit_ctx * c = (hit_ctx *) v;
    (void) thread;
    for (int i = b; i < e; ++i) ++c->hits[i];  // each index belongs to one chunk
}

// Only where clock() counts what all threads compute: Windows counts the time
// that passes, and WebAssembly has no such clock.
#if !defined(_WIN32) && !defined(__EMSCRIPTEN__)
#define HAS_COMPUTE_CLOCK 1
// What the process computes while a pool gets one short job after the other.
static double busy_ms(int threads, int active) {
    ore_pool * p = ore_pool_new(threads);
    ore_pool_set_active_threads(p, active);
    int           hits[64] = { 0 };
    hit_ctx       c        = { hits, 64 };
    const clock_t start    = clock();
    const time_t  second   = time(NULL);
    for (int job = 0; job < 2000 && time(NULL) - second < 5; ++job) {
        ore_parallel_for(p, 64, 1, job_hit, &c);
        nanosleep(&(struct timespec){ 0, 20000 }, NULL);
    }
    const double ms = (double) (clock() - start) * 1e3 / CLOCKS_PER_SEC;
    ore_pool_free(p);
    return ms;
}
#endif

static void test_threads(void) {
    enum { N = 1000 };
#ifdef HAS_COMPUTE_CLOCK
    // Threads that are to stay idle leave their processors to others: they do
    // not look out for the next job. On a busy machine a single comparison says
    // little; threads that do look out never come near in any of them.
    double two = 0, two_of_four = 0;
    int    idle = 0;
    for (int turn = 0; turn < 8 && !idle; ++turn) {
        two         = busy_ms(2, 2);
        two_of_four = busy_ms(4, 2);
        idle        = two_of_four < 1.6 * two;
    }
    CHECK(idle, "threads: two of four compute for %.0f ms, two for %.0f", two_of_four, two);
#endif
    int hits[N];
    for (int threads = 1; threads <= 5; ++threads) {
        ore_pool * p = ore_pool_new(threads);
        CHECK(p != NULL, "cannot make a pool of %d", threads);
        if (!p) continue;
        int bad = 0;
        for (int job = 0; job < 3000; ++job) {
            const int n = 1 + (int) (rnd_u32() % N), grain = 1 + (int) (rnd_u32() % 64);
            memset(hits, 0, sizeof hits);
            hit_ctx c = { hits, n };
            ore_parallel_for(p, n, grain, job_hit, &c);
            for (int i = 0; i < N; ++i) bad += hits[i] != (i < n);
        }
        CHECK(bad == 0, "threads: with %d threads, %d indexes were not done exactly once", threads, bad);
        // Dynamically stepping active threads down and back up must stay exact.
        if (threads >= 2) {
            const int limits[] = { 1, threads, 2, 1, 0 };
            for (size_t li = 0; li < sizeof(limits) / sizeof(limits[0]); ++li) {
                ore_pool_set_active_threads(p, limits[li]);
                const int want = (limits[li] <= 0 || limits[li] > threads) ? threads : limits[li];
                CHECK(ore_pool_active_threads(p) == want, "threads: active limit %d != %d", ore_pool_active_threads(p), want);
                int limit_bad = 0;
                for (int job = 0; job < 200; ++job) {
                    const int n = 1 + (int) (rnd_u32() % N), grain = 1 + (int) (rnd_u32() % 64);
                    memset(hits, 0, sizeof hits);
                    hit_ctx c = { hits, n };
                    ore_parallel_for(p, n, grain, job_hit, &c);
                    for (int i = 0; i < N; ++i) limit_bad += hits[i] != (i < n);
                }
                CHECK(limit_bad == 0, "threads: active=%d on pool=%d had %d bad indexes", want, threads, limit_bad);
            }
        }
        ore_pool_free(p);
    }
    // Freeing a pool immediately after a job while workers are still spinning
    // must not race on the stop flag.
    for (int iter = 0; iter < 40; ++iter) {
        ore_pool * p = ore_pool_new(4);
        CHECK(p != NULL, "threads: spin-free pool %d", iter);
        if (!p) continue;
        memset(hits, 0, 32 * sizeof(int));
        hit_ctx c = { hits, 32 };
        ore_parallel_for(p, 32, 1, job_hit, &c);
        ore_pool_free(p);
    }
}

static void test_quantize_vec_q80_nonfinite(void) {
    float  x[128];
    int8_t xq[128];
    float  xd[4];
    for (int i = 0; i < 128; ++i) x[i] = 0.0f;
    // Block 0: NaN mixed with finite values
    x[0] = 1.0f;
    x[1] = NAN;
    x[2] = -0.5f;
    // Block 1: +Inf and -Inf
    x[32] = INFINITY;
    x[33] = -INFINITY;
    x[34] = 0.25f;
    // Block 2: tiny subnormal amax whose scale d = amax/127 underflows so 1/d overflows to Inf
    x[64] = 1e-38f;
    x[65] = -1e-38f;
    // Block 3: ordinary finite values must match exact quantization
    for (int k = 0; k < 32; ++k) x[96 + k] = (float) (k - 16) * 0.125f;

    ore_quantize_vec_q80(x, 128, xq, xd);

    CHECK(isfinite(xd[0]) && xq[1] == 0, "q80 nan block: xd=%g xq[1]=%d", xd[0], (int) xq[1]);
    CHECK(isfinite(xd[1]) && xq[32] == 0 && xq[33] == 0, "q80 inf block: xd=%g", xd[1]);
    CHECK(isfinite(xd[2]) && xd[2] == 0.0f && xq[64] == 0, "q80 subnormal block: xd=%g xq=%d", xd[2], (int) xq[64]);
    CHECK(fabsf(xd[3] - (2.0f / 127.0f)) < 1e-9f && xq[96] == -127 && xq[96 + 16] == 0 && xq[96 + 31] == 119,
          "q80 normal block altered: xd=%g xq0=%d xq16=%d xq31=%d", xd[3], (int) xq[96], (int) xq[112], (int) xq[127]);
}

// ---- the model file reader --------------------------------------------------------

static size_t put(uint8_t * b, size_t at, const void * p, size_t n) {
    memcpy(b + at, p, n);
    return at + n;
}
static size_t put_u32(uint8_t * b, size_t at, uint32_t v) { return put(b, at, &v, 4); }
static size_t put_u64(uint8_t * b, size_t at, uint64_t v) { return put(b, at, &v, 8); }
static size_t put_str(uint8_t * b, size_t at, const char * s) {
    at = put_u64(b, at, strlen(s));
    return put(b, at, s, strlen(s));
}

static int write_file(const char * path, const uint8_t * b, size_t n) {
    FILE * f = fopen(path, "wb");
    if (!f) return 0;
    const size_t w = fwrite(b, 1, n, f);
    fclose(f);
    return w == n;
}

#if defined(__linux__)
// How many KB of the mapping of `path` this process has in memory.
static long mapped_in_memory(const char * path) {
    // The table names the file itself, not a linked folder on the way to it.
    char         real[4096];
    const char * name = realpath(path, real) ? real : path;
    FILE *       f    = fopen("/proc/self/smaps", "r");
    if (!f) return -1;
    char   line[4096];
    long   kb = -1;
    int    in = 0;
    while (kb < 0 && fgets(line, sizeof line, f)) {
        if (strstr(line, name)) in = 1;
        if (in && sscanf(line, "Rss: %ld kB", &kb) == 1) break;
    }
    fclose(f);
    return kb;
}

// Opening maps a file and reading ahead brings all of it in, so that no
// recognition waits for the disk.
static void test_read_ahead(const char * path, const uint8_t * b, size_t n) {
    const size_t size = 16u << 20;
    uint8_t *    big  = (uint8_t *) calloc(1, size);
    if (!big) return;
    memcpy(big, b, n);
    CHECK(write_file(path, big, size), "cannot write %s", path);
    free(big);
    ore_gguf * g = ore_gguf_open(path, NULL);
    CHECK(g != NULL, "read ahead: the file does not open");
    if (!g) return;
    const long opened = mapped_in_memory(path);
    ore_gguf_read_ahead(g);
    const long read = mapped_in_memory(path);
    CHECK(opened >= 0 && opened < read && read == (long) (size / 1024),
          "read ahead: %ld KB in memory once open, then %ld of %zu", opened, read, size / 1024);
    ore_gguf_close(g);
}
#endif

static void test_gguf(const char * path) {
    uint8_t b[1024];
    size_t  n = 0;
    memset(b, 0, sizeof b);
    n = put(b, n, "GGUF", 4);
    n = put_u32(b, n, 3);
    n = put_u64(b, n, 1);  // tensors
    n = put_u64(b, n, 5);  // key-value pairs
    n = put_str(b, n, "a.count");
    n = put_u32(b, n, 4);  // u32
    n = put_u32(b, n, 24);
    n = put_str(b, n, "a.name");
    n = put_u32(b, n, 8);  // string
    n = put_str(b, n, "parakeet");
    n = put_str(b, n, "a.flag");
    n = put_u32(b, n, 7);  // bool
    b[n++] = 1;
    n      = put_str(b, n, "a.words");
    n      = put_u32(b, n, 9);  // array
    n      = put_u32(b, n, 8);  // of strings
    n      = put_u64(b, n, 2);
    n      = put_str(b, n, "one");
    n      = put_str(b, n, "three");
    n      = put_str(b, n, "a.numbers");
    n      = put_u32(b, n, 9);
    n      = put_u32(b, n, 5);  // of i32
    n      = put_u64(b, n, 3);
    n      = put_u32(b, n, 0);
    n      = put_u32(b, n, 1);
    n      = put_u32(b, n, 4);
    n      = put_str(b, n, "t.weight");
    n      = put_u32(b, n, 2);  // dims
    n      = put_u64(b, n, 3);
    n      = put_u64(b, n, 2);
    n      = put_u32(b, n, 0);  // F32
    n      = put_u64(b, n, 0);  // offset
    n      = (n + 31) / 32 * 32;
    for (int i = 0; i < 6; ++i) {
        const float v = (float) i + 0.5f;
        n             = put(b, n, &v, 4);
    }
    CHECK(write_file(path, b, n), "cannot write %s", path);
    const char * err = NULL;
    ore_gguf *   g   = ore_gguf_open(path, &err);
    CHECK(g != NULL, "reader: a valid file does not open (%s)", err ? err : "");
    if (g) {
        uint32_t     u = 0, nums[3] = { 9, 9, 9 };
        int          flag = 0;
        const char * s    = NULL;
        size_t       len  = 0;
        uint64_t     cnt  = 0;
        ore_tensor   t;
        CHECK(ore_gguf_u32(g, "a.count", &u) && u == 24, "reader: u32");
        CHECK(ore_gguf_str(g, "a.name", &s, &len) && len == 8 && !memcmp(s, "parakeet", 8), "reader: string");
        CHECK(ore_gguf_bool(g, "a.flag", &flag) && flag == 1, "reader: bool");
        CHECK(ore_gguf_str_array(g, "a.words", &cnt) && cnt == 2, "reader: string array");
        CHECK(ore_gguf_str_array_item(g, "a.words", 1, &s, &len) && len == 5 && !memcmp(s, "three", 5),
              "reader: string array item");
        CHECK(ore_gguf_u32_array(g, "a.numbers", nums, 3) == 3 && nums[2] == 4, "reader: number array");
        CHECK(!ore_gguf_u32(g, "a.missing", &u), "reader: a missing key is found");
        CHECK(ore_gguf_tensor(g, "t.weight", &t) && t.dims[0] == 3 && t.dims[1] == 2 && t.bytes == 24 &&
                  ((const float *) t.data)[5] == 5.5f,
              "reader: tensor");
        CHECK(!ore_gguf_tensor(g, "t.other", &t), "reader: a missing tensor is found");
        ore_gguf_close(g);
    }
#if defined(__linux__)
    test_read_ahead(path, b, n);
#endif
    // The same bytes without a file, and they are still the caller's after.
    ore_gguf * in_memory = ore_gguf_open_memory(b, n, &err);
    ore_tensor weight;
    CHECK(in_memory && ore_gguf_tensor(in_memory, "t.weight", &weight) && ((const float *) weight.data)[5] == 5.5f &&
              weight.data > b && weight.data < b + n,
          "reader: a file in memory");
    ore_model_read_ahead(NULL);
    if (in_memory) ore_gguf_read_ahead(in_memory);
    ore_gguf_close(in_memory);
    CHECK(!memcmp(b, "GGUF", 4), "reader: the caller's bytes changed");
    CHECK(!ore_gguf_open_memory(b, n - 1, &err) && err, "reader: a truncated file in memory opens");
    CHECK(!ore_model_open_memory(NULL, 0, &err) && !ore_model_open_memory(b, n, &err),
          "reader: a file that is not a model opens as one");
    // Every shorter file must be refused, not read past its end.
    int opened = 0;
    for (size_t cut = 0; cut < n; ++cut) {
        if (!write_file(path, b, cut)) break;
        ore_gguf * h = ore_gguf_open(path, NULL);
        if (h) {
            ++opened;
            ore_gguf_close(h);
        }
    }
    CHECK(opened == 0, "reader: %d truncated files opened", opened);
    // Misaligned F32 or F16 tensor data (odd offset or alignment=1) must be refused.
    {
        uint8_t mb[512];
        for (uint32_t ttype = 0; ttype <= 1; ++ttype) {
            size_t mn = 0;
            memset(mb, 0, sizeof mb);
            mn = put(mb, mn, "GGUF", 4);
            mn = put_u32(mb, mn, 3);
            mn = put_u64(mb, mn, 1);  // 1 tensor
            mn = put_u64(mb, mn, 1);  // 1 kv: general.alignment = 1
            mn = put_str(mb, mn, "general.alignment");
            mn = put_u32(mb, mn, 4);  // u32
            mn = put_u32(mb, mn, 32);
            mn = put_str(mb, mn, "t.odd");
            mn = put_u32(mb, mn, 1);
            mn = put_u64(mb, mn, 4);
            mn = put_u32(mb, mn, ttype);  // 0=F32, 1=F16
            mn = put_u64(mb, mn, 1);      // odd offset 1 past 32-byte aligned data0
            mn = ((mn + 31u) & ~(size_t) 31u) + 32u;
            const char * merr = NULL;
            ore_gguf *   mg   = ore_gguf_open_memory(mb, mn, &merr);
            CHECK(mg == NULL, "reader: misaligned type %u tensor at odd offset opened", ttype);
            if (mg) ore_gguf_close(mg);
        }
    }
    // A tensor that claims more data than the file holds.
    remove(path);
}

// ---- mel --------------------------------------------------------------------------

static void test_mel(void) {
    ore_mel m;
    CHECK(ore_mel_init(&m, 16000, 512, 400, 160, 128, 0.0f, 8000.0f, 0.97f), "mel: init");
    enum { NS = 16000 };
    float * pcm = (float *) malloc(sizeof(float) * NS);
    for (int i = 0; i < NS; ++i) pcm[i] = 0.3f * sinf(2.0f * 3.14159265f * 440.0f * (float) i / 16000.0f) + 0.01f * rnd_f();
    const int T = ore_mel_frames(&m, NS);
    CHECK(T == 101, "mel: one second is %d frames, not 101", T);
    float * out = (float *) malloc(sizeof(float) * 128 * (size_t) T);
    CHECK(ore_mel_compute(&m, pcm, NS, out), "mel: compute");
    int    bad    = 0;
    double worst  = 0;
    int    loudest = 0;
    double best    = -1e9;
    for (int i = 0; i < 128; ++i) {
        double sum = 0, peak = 0;
        for (int t = 0; t < T - 1; ++t) {
            bad += !isfinite(out[i * T + t]);
            sum += out[i * T + t];
        }
        bad += out[i * T + T - 1] != 0.0f;  // the last frame is padding
        if (fabs(sum / (T - 1)) > worst) worst = fabs(sum / (T - 1));
        (void) peak;
        // Before normalization the 440 Hz band is the loudest; after it every
        // band has mean zero, so look at which filter holds 440 Hz instead.
        if (m.fb[(size_t) i * m.n_freq + 14] > best) {  // bin 14 = 437.5 Hz
            best    = m.fb[(size_t) i * m.n_freq + 14];
            loudest = i;
        }
    }
    CHECK(bad == 0, "mel: %d values are not finite or the last frame is not zero", bad);
    CHECK(worst < 1e-4, "mel: a band's mean is %.3g after normalization", worst);
    CHECK(loudest > 5 && loudest < 20, "mel: 440 Hz falls in filter %d", loudest);
    CHECK(!ore_mel_compute(&m, pcm, 200, out), "mel: a clip of two frames is accepted");
    free(pcm);
    free(out);
    ore_mel_free(&m);

    // Invalid mel frequency bounds or non-finite parameters must be refused.
    CHECK(!ore_mel_init(&m, 16000, 512, 400, 160, 128, 8000.0f, 8000.0f, 0.97f), "mel: f_min == f_max accepted");
    CHECK(!ore_mel_init(&m, 16000, 512, 400, 160, 128, 9000.0f, 8000.0f, 0.97f), "mel: f_min > f_max accepted");
    CHECK(!ore_mel_init(&m, 16000, 512, 400, 160, 128, -1.0f, 8000.0f, 0.97f), "mel: negative f_min accepted");
    CHECK(!ore_mel_init(&m, 16000, 512, 400, 160, 128, NAN, 8000.0f, 0.97f), "mel: NaN f_min accepted");
    CHECK(!ore_mel_init(&m, 16000, 512, 400, 160, 128, 0.0f, INFINITY, 0.97f), "mel: Inf f_max accepted");
    CHECK(!ore_mel_init(&m, 16000, 512, 400, 160, 128, 0.0f, 8000.0f, NAN), "mel: NaN pre_emphasis accepted");
}

// ---- short-clip TDT decoder rescan -----------------------------------------------

static void set_frame_logits(float * proj, int t, int JH, float tok0, float tok1, float blank_v, int dur_idx) {
    float * row = proj + (size_t) t * (size_t) JH;
    for (int i = 0; i < JH; ++i) row[i] = 0.0f;
    // All values stay positive so ReLU(proj + 0) passes them through untouched.
    row[0] = tok0;
    row[1] = tok1;
    row[2] = blank_v;
    row[3 + dur_idx] = 5.0f;
}

static void test_short_clip_rescan(void) {
    // Minimal synthetic TDT model: 3 token classes (0="hi", 1="ok", 2=blank) and
    // 5 durations {0,1,2,3,4}, JH=8 so out_w is the 8x8 identity and LSTM/pred
    // weights are zero (pred_proj == 0 on every step).
    enum { H = 4, L = 1, JH = 8, NT = 3, ND = 5 };
    struct ore_model m;
    memset(&m, 0, sizeof m);
    m.pred_hidden  = H;
    m.pred_layers  = L;
    m.joint_hidden = JH;
    m.n_token_cls  = NT;
    m.blank_id     = 2;
    m.n_dur        = ND;
    m.joint_n      = NT + ND;
    m.max_symbols  = 10;
    for (int i = 0; i < ND; ++i) m.durations[i] = i;

    float * zero_embed = (float *) calloc((size_t) NT * H, sizeof(float));
    float * zero_wx    = (float *) calloc((size_t) 4 * H * H, sizeof(float));
    float * zero_wh    = (float *) calloc((size_t) 4 * H * H, sizeof(float));
    float * zero_lb    = (float *) calloc((size_t) 4 * H, sizeof(float));
    float * zero_pw    = (float *) calloc((size_t) JH * H, sizeof(float));
    float * zero_pb    = (float *) calloc((size_t) JH, sizeof(float));
    float * eye_ow     = (float *) calloc((size_t) JH * JH, sizeof(float));
    float * zero_ob    = (float *) calloc((size_t) JH, sizeof(float));
    for (int i = 0; i < JH; ++i) eye_ow[i * JH + i] = 1.0f;

    m.embed.f32      = zero_embed;
    m.lstm_wx[0].f32 = zero_wx;
    m.lstm_wh[0].f32 = zero_wh;
    m.lstm_b         = zero_lb;
    m.pred_w.f32     = zero_pw;
    m.pred_b         = zero_pb;
    m.out_w.f32      = eye_ow;
    m.out_b          = zero_ob;

    struct ore_session s;
    memset(&s, 0, sizeof s);
    s.m          = &m;
    s.k          = &ore_kernels_generic;
    s.n_threads  = 1;
    s.beam_width = 1;

    float proj[64 * JH];

    // Case 1: short clip (T=15) with negative onset margin (-0.45) stays empty
    // under unbiased rescan (no onset bias on ORE_SCAN_FRAGMENT).
    for (int t = 0; t < 15; ++t) set_frame_logits(proj, t, JH, 1.0f, 1.0f, 9.0f, 1);
    set_frame_logits(proj, 1, JH, 7.55f, 1.0f, 8.0f, 1);
    s.dec.ext_enc_proj = proj;
    CHECK(ore_decode(&s, NULL, 15, ORE_SCAN_FRAGMENT), "decoder: fragment rescan failed");
    CHECK(s.dec.n_raw == 0, "decoder: short fragment emitted %d tokens", s.dec.n_raw);

    // Case 2: short silent/noise clip (all frames <= -3.0 margin) must stay empty.
    for (int t = 0; t < 15; ++t) set_frame_logits(proj, t, JH, 5.0f, 1.0f, 8.0f, 4);
    s.dec.ext_enc_proj = proj;
    CHECK(ore_decode(&s, NULL, 15, ORE_SCAN_FRAGMENT), "decoder: short silence decode failed");
    CHECK(s.dec.n_raw == 0, "decoder: short silence emitted %d tokens (expected 0)", s.dec.n_raw);

    // Case 3: long clip (T=40) with negative onset margin stays empty on unbiased rescan.
    for (int t = 0; t < 40; ++t) set_frame_logits(proj, t, JH, 1.0f, 1.0f, 9.0f, 1);
    set_frame_logits(proj, 1, JH, 7.55f, 1.0f, 8.0f, 1);
    s.dec.ext_enc_proj = proj;
    CHECK(ore_decode(&s, NULL, 40, ORE_SCAN_FRAGMENT), "decoder: long clip decode failed");
    CHECK(s.dec.n_raw == 0, "decoder: long clip rescan triggered unexpectedly (%d tokens)", s.dec.n_raw);

    // Case 4: long clip (T=61, ~4.9s like fleurs/en_us/1889-111.wav) where
    // frame 0 predicts blank + dur=4, leaping straight past a genuine positive-margin
    // onset at frame 1 (+1.0 above blank) and continuation at frame 2 (+3.0).
    for (int t = 0; t < 61; ++t) set_frame_logits(proj, t, JH, 1.0f, 1.0f, 9.0f, 4);
    set_frame_logits(proj, 0, JH, 2.0f, 1.0f, 8.0f, 4);     // blank dur=4 jumps 0 -> 4
    set_frame_logits(proj, 1, JH, 9.0f, 1.0f, 8.0f, 1);     // positive margin +1.0 over blank
    set_frame_logits(proj, 2, JH, 1.0f, 11.0f, 8.0f, 1);    // strong continuation +3.0
    s.dec.ext_enc_proj = proj;
    CHECK(ore_decode(&s, NULL, 61, ORE_SCAN_FRAGMENT), "decoder: long leap-over decode failed");
    CHECK(s.dec.n_raw == 2 && s.dec.raw[0].id == 0 && s.dec.raw[1].id == 1,
          "decoder: long leap-over emitted %d tokens (expected 2: [0, 1])", s.dec.n_raw);

    // Case 5: ore_decode_onset_rescue unlocks a blank-suppressed foreground
    // utterance (T=40, onset -3.0 below blank) while restoring unbiased blank
    // logits before confidence is computed (biased [5,1,4.5] gives ~0.37;
    // unbiased [5,1,8] gives ~0.82) and keeping deep silence (-10.0) empty.
    for (int t = 0; t < 40; ++t) set_frame_logits(proj, t, JH, 1.0f, 1.0f, 9.0f, 4);
    set_frame_logits(proj, 3, JH, 5.0f, 1.0f, 8.0f, 1);     // onset -3.0 below blank
    s.dec.ext_enc_proj = proj;
    CHECK(ore_decode(&s, NULL, 40, ORE_SCAN_FRAGMENT), "decoder: suppressed baseline failed");
    CHECK(s.dec.n_raw == 0, "decoder: suppressed baseline should stay 0 before rescue");
    CHECK(ore_decode_onset_rescue(&s, NULL, 40, 3.5f, 1), "decoder: onset rescue failed");
    CHECK(s.dec.n_raw == 1 && s.dec.raw[0].id == 0 && s.dec.raw[0].step == 3,
          "decoder: onset rescue emitted %d tokens (expected 1 at step 3)", s.dec.n_raw);
    CHECK(s.dec.n_raw >= 1 && s.dec.raw[0].p > 0.7f,
          "decoder: rescued onset confidence %.3f should reflect unbiased logits",
          s.dec.n_raw >= 1 ? s.dec.raw[0].p : -1.0f);

    for (int t = 0; t < 40; ++t) set_frame_logits(proj, t, JH, -2.0f, -2.0f, 8.0f, 4);
    s.dec.ext_enc_proj = proj;
    CHECK(ore_decode_onset_rescue(&s, NULL, 40, 5.0f, 1), "decoder: silence rescue failed");
    CHECK(s.dec.n_raw == 0, "decoder: silence rescue emitted %d tokens (expected 0)", s.dec.n_raw);

    // A long run of four-frame blanks can miss the first word of
    // a sentence. Recover it in place, keeping both neighbours verbatim.
    {
        const char * pieces[NT] = { "▁hi", "▁ok", "<blank>" };
        uint32_t lengths[NT] = { 5, 5, 7 };
        uint8_t types[NT] = { 1, 1, 3 };
        m.vocab.n_tokens = NT;
        m.vocab.piece = pieces;
        m.vocab.piece_len = lengths;
        m.vocab.type = types;
        m.vocab.unk_id = -1;
        float window[96 * JH];
        for (int t = 0; t < 96; ++t) set_frame_logits(window, t, JH, 1.0f, 1.0f, 10.0f, 4);
        for (int t = 5; t < 88; t += 4) set_frame_logits(window, t, JH, 1.0f, 12.0f, 1.0f, 4);
        set_frame_logits(window, 0, JH, 12.0f, 1.0f, 1.0f, 4);
        set_frame_logits(window, 92, JH, 12.0f, 1.0f, 1.0f, 4);
        s.dec.ext_enc_proj = window;
        CHECK(ore_decode(&s, NULL, 96, ORE_SCAN_NONE) && s.dec.n_raw == 2, "expected a missing middle");
        CHECK(ore_refill_gap(&s, 1, 4, 92, NULL, 0, 0, 0), "retry failed");
        CHECK(s.dec.n_raw == 23 && s.dec.raw[0].step == 0 && s.dec.raw[1].step == 5 &&
                  s.dec.raw[21].step == 85 && s.dec.raw[22].step == 92,
              "retry must preserve global token order and both neighbours");
        for (int t = 4; t < 92; ++t) set_frame_logits(window, t, JH, 1.0f, 1.0f, 10.0f, 4);
        CHECK(ore_decode(&s, NULL, 96, ORE_SCAN_NONE) && s.dec.n_raw == 2, "expected a pause");
        CHECK(ore_refill_gap(&s, 1, 4, 92, NULL, 0, 0, 0) && s.dec.n_raw == 2 && s.dec.raw[1].step == 92,
              "a real pause must keep its original boundaries");

        // The first word of a passage lies 1.2 nats behind silence. Without
        // it the look catches one word beside the passage and steps past the
        // rest. A push finds the first word, and with it all of them.
        for (int t = 5; t < 88; t += 4) set_frame_logits(window, t, JH, 1.0f, 12.0f, 1.0f, 4);
        set_frame_logits(window, 5, JH, 13.0f, 1.0f, 14.2f, 4);
        set_frame_logits(window, 6, JH, 1.0f, 12.0f, 1.0f, 4);
        CHECK(ore_decode(&s, NULL, 96, ORE_SCAN_NONE) && s.dec.n_raw == 2, "push: expected a missing middle");
        CHECK(ore_refill_gap(&s, 1, 4, 92, NULL, 0, 0, 0) && s.dec.n_raw == 2,
              "push: without one the passage stays lost, got %d tokens", s.dec.n_raw);
        CHECK(ore_refill_gap(&s, 1, 4, 92, NULL, 0, 0, 1) && s.dec.n_raw == 23 && s.dec.raw[1].id == 0 &&
                  s.dec.raw[1].step == 5 && s.dec.raw[2].step == 9 && s.dec.raw[22].step == 92,
              "push: the first word must come back with its passage, got %d tokens", s.dec.n_raw);
        // One word more is not worth a harder push.
        set_frame_logits(window, 6, JH, 1.0f, 1.0f, 10.0f, 4);
        CHECK(ore_decode(&s, NULL, 96, ORE_SCAN_NONE) && ore_read_passage(&s, 4, 92) && s.dec.n_raw == 20 &&
                  s.dec.raw[0].step == 5,
              "push: the gentlest one that finds the passage wins, got %d tokens", s.dec.n_raw);
        // The hardest push writes into noise too: one word, or many unsure ones.
        for (int t = 4; t < 92; ++t) set_frame_logits(window, t, JH, 6.5f, 1.0f, 10.0f, 4);
        CHECK(ore_read_passage(&s, 4, 92) && s.dec.n_raw == 0, "push: one word is not a passage");
        for (int t = 9; t < 88; t += 4) set_frame_logits(window, t, JH, 3.0f, 3.3f, 3.0f, 4);
        CHECK(ore_read_passage(&s, 4, 92) && s.dec.n_raw == 0, "push: unsure words are not a passage");
        CHECK(ore_decode(&s, NULL, 96, ORE_SCAN_NONE), "push: decode failed");
        // Four guesses leave the gap as found, with or without the voice
        // lock: in a pause it holds other people's words. One guess may look
        // again.
        const int saved_width = s.beam_width, saved_owner = s.has_owner;
        s.beam_width = 4;
        s.has_owner  = 0;
        CHECK(!ore_gap_retry_allowed(&s), "gap: four guesses without the lock must not look again");
        s.has_owner = 1;
        CHECK(!ore_gap_retry_allowed(&s), "gap: four guesses with the lock must not look again");
        s.beam_width = 1;
        CHECK(ore_gap_retry_allowed(&s), "gap: one guess with the lock should look again");
        s.beam_width = 1;
        s.has_owner  = 0;
        CHECK(ore_gap_retry_allowed(&s), "gap: one guess should look again");
        s.beam_width = saved_width;
        s.has_owner  = saved_owner;

        // Doubt weighs until a word begins, and never changes the words.
        for (int t = 0; t < 96; ++t) set_frame_logits(window, t, JH, 1.0f, 1.0f, 10.0f, 4);
        set_frame_logits(window, 8, JH, 11.0f, 1.0f, 10.0f, 4);   // a word 1 nat above silence
        set_frame_logits(window, 12, JH, 1.0f, 10.5f, 10.0f, 4);  // one 0.5 above, after it
        CHECK(ore_decode(&s, NULL, 96, ORE_SCAN_NONE) && s.dec.n_raw == 2, "doubt: expected two words");
        CHECK(ore_words_hold(&s, 0.9f) == 1, "doubt: words that win by more hold");
        CHECK(ore_words_hold(&s, 1.1f) == 0, "doubt: words that win by less fall silent");
        CHECK(s.dec.n_raw == 2 && s.dec.raw[0].id == 0 && s.dec.raw[0].step == 8 && s.dec.raw[1].id == 1 &&
                  s.dec.raw[1].step == 12,
              "doubt: the look must leave the words as they were");
        for (int t = 0; t < 96; ++t) set_frame_logits(window, t, JH, 10.2f, 1.0f, 10.0f, 1);
        CHECK(ore_decode(&s, NULL, 96, ORE_SCAN_NONE) && s.dec.n_raw == 96 && ore_words_hold(&s, 5.0f) == 1,
              "doubt: more than a few words are not asked");
        s.dec.ext_enc_proj = proj;
        memset(&m.vocab, 0, sizeof m.vocab);
    }

    // Case 7: TDT beam search (beam=4) must not let a losing blank borrow the
    // winning token's multi-frame duration jump to teleport past spoken frames.
    // Frame 0: tok 0 wins (+1.0 over blank) with dur=4 (word span).
    // Frames 1..3: speech strongly beats blank (+9.0).
    // Frames 4..9: an un-started blank state (h[0]==0) coasts on blank (~0 cost),
    // while an unlocked speech state (h[0]>0) emits 6 split-mass tokens (~-4.2).
    // Without clamping losing blanks to dur=1, blank teleports 0 -> 4, skips
    // frames 1..3, and beats the real speech path with 0 tokens.
    {
        float * ew = (float *) calloc((size_t) NT * H, sizeof(float));
        float * wx = (float *) calloc((size_t) 4 * H * H, sizeof(float));
        float * lb = (float *) calloc((size_t) 4 * H, sizeof(float));
        float * pw = (float *) calloc((size_t) JH * H, sizeof(float));
        ew[0 * H + 0]        = 4.0f;   // embed(tok 0)[0] = 4 -> h[0] ~ +0.99
        ew[1 * H + 0]        = 4.0f;   // embed(tok 1)[0] = 4 -> keeps h[0] ~ +0.99
        wx[2 * H * H + 0]    = 1.0f;   // g gate reads x[0]
        lb[0 * H + 0]        = 6.0f;   // i gate ~ 1
        lb[1 * H + 0]        = -6.0f;  // f gate ~ 0
        lb[3 * H + 0]        = 6.0f;   // o gate ~ 1
        // Once speech unlocks (h[0] ~ 0.76), frames 4..9 emit split-mass tokens at dur=1.
        pw[0 * H + 0]        = 16.0f;
        pw[1 * H + 0]        = 15.9f;
        pw[(NT + 1) * H + 0] = 18.0f;
        pw[(NT + 4) * H + 0] = -18.0f;
        m.embed.f32      = ew;
        m.lstm_wx[0].f32 = wx;
        m.lstm_b         = lb;
        m.pred_w.f32     = pw;

        for (int t = 0; t < 10; ++t) set_frame_logits(proj, t, JH, 1.0f, 1.0f, 10.0f, 4);
        set_frame_logits(proj, 0, JH, 10.0f, 1.0f, 9.0f, 4);   // tok 0 wins (+1.0), dur=4
        for (int t = 1; t <= 3; ++t) set_frame_logits(proj, t, JH, 10.0f, 1.0f, 1.0f, 1);

        s.beam_width       = 4;
        s.dec.ext_enc_proj = proj;
        CHECK(ore_decode(&s, NULL, 10, ORE_SCAN_FRAGMENT), "decoder: beam blank-teleport decode failed");
        CHECK(s.dec.n_raw >= 5 && s.dec.raw[0].step == 0,
              "decoder: beam blank-teleport skipped spoken frames (n_raw=%d)", s.dec.n_raw);
        s.beam_width     = 1;
        m.embed.f32      = zero_embed;
        m.lstm_wx[0].f32 = zero_wx;
        m.lstm_b         = zero_lb;
        m.pred_w.f32     = zero_pw;
        free(ew);
        free(wx);
        free(lb);
        free(pw);
    }

    // A global budget must not let one zero-duration token consume
    // every remaining frame. The next frame still has a real word.
    m.global_budget = 1;
    for (int t = 0; t < 13; ++t) set_frame_logits(proj, t, JH, 1.0f, 1.0f, 9.0f, 4);
    set_frame_logits(proj, 1, JH, 11.0f, 1.0f, 8.0f, 0);
    set_frame_logits(proj, 2, JH, 1.0f, 11.0f, 8.0f, 1);
    CHECK(ore_decode_onset_rescue(&s, NULL, 13, 0.0f, 1), "decoder: stalled rescan failed");
    CHECK(s.dec.n_raw == m.max_symbols + 1 && s.dec.raw[m.max_symbols].step == 2,
          "decoder: stalled frame consumed the global budget (%d tokens)", s.dec.n_raw);
    m.global_budget = 0;

    // Greedy can spend a frame's entire budget repeating one token. The
    // ordinary path should recover the next real word without changing
    // the session's search width or the onset rescue policy above.
    for (int t = 0; t < 13; ++t) set_frame_logits(proj, t, JH, 1.0f, 1.0f, 9.0f, 1);
    set_frame_logits(proj, 1, JH, 11.0f, 1.0f, 8.0f, 0);
    set_frame_logits(proj, 2, JH, 1.0f, 11.0f, 8.0f, 1);
    s.dec.ext_enc_proj = proj;
    CHECK(ore_decode(&s, NULL, 13, ORE_SCAN_NONE), "decoder: stalled first pass failed");
    CHECK(s.dec.n_raw == 1 && s.dec.raw[0].step == 2 && s.dec.raw[0].id == 1,
          "decoder: stalled first pass obscured the next word (%d tokens)", s.dec.n_raw);
    CHECK(s.beam_width == 1, "decoder: changed the next request's search width");

    // On a fragmented take, the unbiased rescan must not put back a loop
    // rejected by the first pass. A genuine onset skipped by a long blank
    // must still be audible on the same session's next fragment.
    set_frame_logits(proj, 2, JH, 1.0f, 1.0f, 9.0f, 1);
    s.dec.ext_enc_proj = proj;
    CHECK(ore_decode(&s, NULL, 13, ORE_SCAN_FRAGMENT), "decoder: fragment loop retry failed");
    CHECK(s.dec.n_raw == 0, "decoder: fragment restored a rejected loop (%d tokens)", s.dec.n_raw);
    set_frame_logits(proj, 0, JH, 1.0f, 1.0f, 9.0f, 4);
    set_frame_logits(proj, 2, JH, 1.0f, 11.0f, 8.0f, 1);
    s.dec.ext_enc_proj = proj;
    CHECK(ore_decode(&s, NULL, 13, ORE_SCAN_FRAGMENT), "decoder: skipped fragment onset failed");
    CHECK(s.dec.n_raw == 1 && s.dec.raw[0].step == 2 && s.dec.raw[0].id == 1,
          "decoder: fragment loop hid a real onset (%d tokens)", s.dec.n_raw);
    CHECK(s.beam_width == 1, "decoder: fragment changed the next request's search width");

    // Release decoder scratch allocated by ore_decode.
    ore_buf * dbuf[] = { &s.dec.enc_proj, &s.dec.pred_proj, &s.dec.state, &s.dec.logits, &s.dec.probs,
                         &s.dec.boosted,  &s.dec.gates,     &s.dec.recur, &s.dec.act,    &s.dec.x };
    for (size_t i = 0; i < sizeof(dbuf) / sizeof(dbuf[0]); ++i) ore_free(dbuf[i]->p);
    free(s.dec.raw);
    free(zero_embed);
    free(zero_wx);
    free(zero_wh);
    free(zero_lb);
    free(zero_pw);
    free(zero_pb);
    free(eye_ow);
    free(zero_ob);
}

static void test_greek_final_sigma(void) {
    struct {
        const char * in;
        const char * want;
    } cases[] = {
        { "ο κόσμοσ, το σπίτι και ο λόγοσ.", "ο κόσμος, το σπίτι και ο λόγος." },
        { "σ' αγαπώ", "σ' αγαπώ" },
        { "Μάρτιοσ-Απρίλιοσ· τέλοσ!", "Μάρτιος-Απρίλιος· τέλος!" },
        { "σπίτι αστέρι κόσμοσ", "σπίτι αστέρι κόσμος" },
        { "hello world, привет мир, 123", "hello world, привет мир, 123" },
    };
    for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); ++i) {
        char buf[256];
        snprintf(buf, sizeof(buf), "%s", cases[i].in);
        ore_fix_greek_final_sigma(buf, strlen(buf));
        CHECK(strcmp(buf, cases[i].want) == 0, "greek final sigma case %zu: got '%s', want '%s'", i, buf, cases[i].want);
    }
}

// A piece the alphabet lacks is written as the letter its word shows, or left out.
static void test_letters_the_alphabet_lacks(void) {
    // "?" is the unknown piece, "|" parts two pieces, "_" is the word marker.
    struct {
        const char * in;
        const char * want;
    } cases[] = {
        { "_τη|?|_φ|ίλη|?|.", " της φίλης." },
        { "_Ζή|τω|_ό|σ|?", " Ζήτω όσ" },             // a final σ is turned into ς later
        { "_τον|?|_πω|?|τα", " τον πωτα" },            // no ς after a consonant or inside a word
        { "_вс|?|_е|щ|?|,|_сво|?|_бель|?", " всё ещё, своё бельё" },
        { "_ч|?|рный|_самол|?|т", " чёрный самолёт" },
        { "_В|с|?|-|таки", " Всё-таки" },
        { "_|?|лк|а|_|?|Москва|?", " ёлка Москва" },   // quote marks stay out
        { "_п|?|ять|_об|?|єкт", " п'ять об'єкт" },
        { "_l|?|h|ôtel|_qu|?|une|_C|?|est", " l'hôtel qu'une C'est" },
        { "_dell|?|acqua|_don|?|t|_it|?|s", " dell'acqua don't it's" },
        { "_word|?|hand|_|?|Beth|?|_and", " wordhand Beth and" },
        { "_L|?|Or|éal|_R|?|D|_S|?|P|_AT|?|T", " L'Oréal RD SP ATT" },
        { "_день|?|_|?|_night|?", " день  night" },
        { "?", "" },
        { "?|?|_вс|?|?", " всё" },
    };
    for (size_t c = 0; c < sizeof(cases) / sizeof(cases[0]); ++c) {
        char          buf[256], bytes[512], out[1024];
        const char *  piece[64];
        uint32_t      len[64];
        uint8_t       type[64];
        ore_raw_token raw[64];
        int           n = 0;
        size_t        b = 0, w = 0;
        memset(raw, 0, sizeof(raw));
        snprintf(buf, sizeof(buf), "%s", cases[c].in);
        for (char * p = strtok(buf, "|"); p && n < 64; p = strtok(NULL, "|"), ++n) {
            const size_t from = b;
            type[n]           = strcmp(p, "?") == 0 ? 2 : 1;
            if (type[n] == 2) {
                memcpy(bytes + b, "<unk>", 5);
                b += 5;
            } else {
                for (; *p; ++p) {
                    if (*p == '_') {
                        memcpy(bytes + b, "\xE2\x96\x81", 3);
                        b += 3;
                    } else {
                        bytes[b++] = *p;
                    }
                }
            }
            piece[n]  = bytes + from;
            len[n]    = (uint32_t) (b - from);
            raw[n].id = n;
        }
        struct ore_model * m = (struct ore_model *) calloc(1, sizeof(*m));
        if (!m) return;
        m->vocab.n_tokens  = n;
        m->vocab.piece     = piece;
        m->vocab.piece_len = len;
        m->vocab.type      = type;
        m->vocab.unk_id    = -1;
        for (int i = 0; i < n; ++i) w += ore_raw_text(m, raw, n, i, out + w);
        out[w] = 0;
        CHECK(strcmp(out, cases[c].want) == 0, "missing letter case %zu: got '%s', want '%s'", c, out, cases[c].want);
        free(m);
    }
}

static void test_decoder_lstm_and_prewarm(void) {
    // NULL wake/prewarm must be safe no-ops.
    ore_session_wake_gpu(NULL);
    ore_session_prewarm_gpu(NULL);

    // Non-zero LSTM weights across 2 layers with 4*H = 1024 rows so the
    // multi-threaded fused gemv_mat_pair path (wx + wh in one dispatch) is
    // genuinely exercised and verified against a scalar float reference.
    enum { H = 256, L = 2, JH = 16, NT = 4, ND = 5 };
    struct ore_model m;
    memset(&m, 0, sizeof m);
    m.pred_hidden  = H;
    m.pred_layers  = L;
    m.joint_hidden = JH;
    m.n_token_cls  = NT;
    m.blank_id     = NT - 1;
    m.n_dur        = ND;
    m.joint_n      = NT + ND;
    m.max_symbols  = 10;
    for (int i = 0; i < ND; ++i) m.durations[i] = i;

    float * embed = (float *) calloc((size_t) NT * H, sizeof(float));
    float * wx0   = (float *) calloc((size_t) 4 * H * H, sizeof(float));
    float * wh0   = (float *) calloc((size_t) 4 * H * H, sizeof(float));
    float * wx1   = (float *) calloc((size_t) 4 * H * H, sizeof(float));
    float * wh1   = (float *) calloc((size_t) 4 * H * H, sizeof(float));
    float * lb    = (float *) calloc((size_t) L * 4 * H, sizeof(float));
    float * pw    = (float *) calloc((size_t) JH * H, sizeof(float));
    float * pb    = (float *) calloc((size_t) JH, sizeof(float));
    float * ow    = (float *) calloc((size_t) JH * JH, sizeof(float));
    float * ob    = (float *) calloc((size_t) JH, sizeof(float));
    for (int i = 0; i < NT * H; ++i) embed[i] = rnd_f() * 0.25f;
    for (int i = 0; i < 4 * H * H; ++i) {
        wx0[i] = rnd_f() * 0.15f;
        wh0[i] = rnd_f() * 0.15f;
        wx1[i] = rnd_f() * 0.15f;
        wh1[i] = rnd_f() * 0.15f;
    }
    for (int i = 0; i < L * 4 * H; ++i) lb[i] = rnd_f() * 0.05f;
    for (int i = 0; i < JH * H; ++i) pw[i] = rnd_f() * 0.03f;
    for (int i = 0; i < JH; ++i) ow[i * JH + i] = 1.0f;

    m.embed.f32      = embed;
    m.lstm_wx[0].f32 = wx0;
    m.lstm_wh[0].f32 = wh0;
    m.lstm_wx[1].f32 = wx1;
    m.lstm_wh[1].f32 = wh1;
    m.lstm_b         = lb;
    m.pred_w.f32     = pw;
    m.pred_b         = pb;
    m.out_w.f32      = ow;
    m.out_b          = ob;

    // 3 frames: emit token 0, then token 1 (with non-zero h,c!), then blank.
    // Token 2 has a very negative logit (-30.0) to exercise the -20.0 tail skip.
    float proj[3 * JH];
    memset(proj, 0, sizeof proj);
    // Frame 0: token 0 strongly favored (dur 1)
    proj[0 * JH + 0] = 9.0f;
    proj[0 * JH + 1] = 2.0f;
    proj[0 * JH + 2] = -25.0f;
    proj[0 * JH + 3] = 1.0f;
    proj[0 * JH + NT + 1] = 10.0f;
    // Frame 1: token 1 strongly favored (dur 1)
    proj[1 * JH + 0] = 1.0f;
    proj[1 * JH + 1] = 8.5f;
    proj[1 * JH + 2] = -25.0f;
    proj[1 * JH + 3] = 2.0f;
    proj[1 * JH + NT + 1] = 10.0f;
    // Frame 2: blank (dur 1)
    proj[2 * JH + 3] = 10.0f;
    proj[2 * JH + NT + 1] = 10.0f;

    struct ore_session s1, s2;
    memset(&s1, 0, sizeof s1);
    memset(&s2, 0, sizeof s2);
    s1.m = s2.m = &m;
    s1.k = s2.k = ore_kernels_pick();
    s1.n_threads = 1;
    s1.beam_width = 1;
    s2.n_threads = 2;
    s2.pool = ore_pool_new(2);
    s2.beam_width = 1;
    CHECK(s2.pool != NULL, "decoder lstm: pool_new(2) failed");

    s1.dec.ext_enc_proj = proj;
    s2.dec.ext_enc_proj = proj;
    CHECK(ore_decode(&s1, NULL, 3, ORE_SCAN_FRAGMENT), "decoder lstm: 1-thread decode failed");
    CHECK(ore_decode(&s2, NULL, 3, ORE_SCAN_FRAGMENT), "decoder lstm: 2-thread decode failed");
    CHECK(s1.dec.n_raw == 2 && s2.dec.n_raw == 2,
          "decoder lstm: expected 2 tokens, got %d / %d", s1.dec.n_raw, s2.dec.n_raw);
    for (int i = 0; i < 2 && i < s1.dec.n_raw && i < s2.dec.n_raw; ++i) {
        CHECK(s1.dec.raw[i].id == s2.dec.raw[i].id, "decoder lstm: token %d mismatch", i);
        CHECK(fabsf(s1.dec.raw[i].p - s2.dec.raw[i].p) < 1e-5f,
              "decoder lstm: confidence mismatch %.6f vs %.6f", s1.dec.raw[i].p, s2.dec.raw[i].p);
    }

    // Scalar reference LSTM check for the final hidden/cell state after initial
    // SOS (-1) and emitted tokens [0, 1].
    float ref_h[L][H], ref_c[L][H];
    memset(ref_h, 0, sizeof ref_h);
    memset(ref_c, 0, sizeof ref_c);
    const int seq[3] = { -1, 0, 1 };
    for (int step = 0; step < 3; ++step) {
        float x[H];
        if (seq[step] < 0) memset(x, 0, sizeof x);
        else memcpy(x, embed + seq[step] * H, sizeof x);
        for (int l = 0; l < L; ++l) {
            const float * wx = l == 0 ? wx0 : wx1;
            const float * wh = l == 0 ? wh0 : wh1;
            const float * b  = lb + l * 4 * H;
            float g[4 * H];
            for (int r = 0; r < 4 * H; ++r) {
                float acc = b[r];
                for (int c = 0; c < H; ++c) acc += wx[r * H + c] * x[c] + wh[r * H + c] * ref_h[l][c];
                g[r] = acc;
            }
            for (int i = 0; i < H; ++i) {
                float gi = 1.0f / (1.0f + expf(-g[i]));
                float gf = 1.0f / (1.0f + expf(-g[H + i]));
                float gg = tanhf(g[2 * H + i]);
                float go = 1.0f / (1.0f + expf(-g[3 * H + i]));
                ref_c[l][i] = gf * ref_c[l][i] + gi * gg;
                ref_h[l][i] = go * tanhf(ref_c[l][i]);
                x[i] = ref_h[l][i];
            }
        }
    }
    // Ping-pong state buffer: after emitting 2 tokens then blank on frame 2,
    // `st + 2*L*H` holds the state after seq=[-1, 0, 1] (written by predictor_step
    // for token 1) and must match both the scalar reference and the 1-thread run.
    const float * got_st1 = (const float *) s1.dec.state.p + (size_t) 2 * L * H;
    const float * got_st2 = (const float *) s2.dec.state.p + (size_t) 2 * L * H;
    float max_err = 0.0f, max_par_err = 0.0f;
    for (int l = 0; l < L; ++l) {
        for (int i = 0; i < H; ++i) {
            float eh = fabsf(got_st2[l * 2 * H + i] - ref_h[l][i]);
            float ec = fabsf(got_st2[l * 2 * H + H + i] - ref_c[l][i]);
            float ph = fabsf(got_st2[l * 2 * H + i] - got_st1[l * 2 * H + i]);
            float pc = fabsf(got_st2[l * 2 * H + H + i] - got_st1[l * 2 * H + H + i]);
            if (eh > max_err) max_err = eh;
            if (ec > max_err) max_err = ec;
            if (ph > max_par_err) max_par_err = ph;
            if (pc > max_par_err) max_par_err = pc;
        }
    }
    CHECK(max_err < 1e-5f, "decoder lstm: fused gemv_mat_pair state err %.2e", max_err);
    CHECK(max_par_err < 1e-5f, "decoder lstm: 1t vs 2t state err %.2e", max_par_err);

    ore_pool_free(s2.pool);
    ore_buf * db1[] = { &s1.dec.enc_proj, &s1.dec.pred_proj, &s1.dec.state, &s1.dec.logits, &s1.dec.probs,
                        &s1.dec.boosted,  &s1.dec.gates,     &s1.dec.recur, &s1.dec.act,    &s1.dec.x };
    ore_buf * db2[] = { &s2.dec.enc_proj, &s2.dec.pred_proj, &s2.dec.state, &s2.dec.logits, &s2.dec.probs,
                        &s2.dec.boosted,  &s2.dec.gates,     &s2.dec.recur, &s2.dec.act,    &s2.dec.x };
    for (size_t i = 0; i < sizeof(db1) / sizeof(db1[0]); ++i) {
        ore_free(db1[i]->p);
        ore_free(db2[i]->p);
    }
    free(s1.dec.raw);
    free(s2.dec.raw);
    free(embed);
    free(wx0);
    free(wh0);
    free(wx1);
    free(wh1);
    free(lb);
    free(pw);
    free(pb);
    free(ow);
    free(ob);
}

static void test_boost_beam_and_span_score(void) {
    // Synthetic TDT model with a tiny SentencePiece vocab:
    //   0: "▁Q"   1: "w"   2: "en"   3: "▁Qu"   4: "▁apple"   5: "▁bad"   6: blank
    // Durations: {0, 1, 2, 3, 4}, JH = 16, out_w = identity on logits 0..(NT+ND-1).
    enum { H = 4, L = 1, JH = 16, NT = 7, ND = 5 };
    const char * pieces[NT] = {
        "\xE2\x96\x81Q", "w", "en", "\xE2\x96\x81Qu", "\xE2\x96\x81""apple", "\xE2\x96\x81""bad", "<blank>"
    };
    uint32_t plen[NT];
    uint8_t  ptype[NT];
    for (int i = 0; i < NT; ++i) {
        plen[i]  = (uint32_t) strlen(pieces[i]);
        ptype[i] = (i == NT - 1) ? 3 : 1;
    }

    struct ore_model m;
    memset(&m, 0, sizeof m);
    m.pred_hidden       = H;
    m.pred_layers       = L;
    m.joint_hidden      = JH;
    m.n_token_cls       = NT;
    m.blank_id          = NT - 1;
    m.n_dur             = ND;
    m.joint_n           = NT + ND;
    m.max_symbols       = 10;
    m.mel.sample_rate   = 16000;
    m.mel.hop_length    = 160;  // 80 ms per encoder frame
    m.vocab.n_tokens    = NT;
    m.vocab.piece       = pieces;
    m.vocab.piece_len   = plen;
    m.vocab.type        = ptype;
    m.vocab.unk_id      = -1;
    for (int i = 0; i < ND; ++i) m.durations[i] = i;

    ore_raw_token phrase[8];
    for (int i = 0; i < 8; ++i)
        phrase[i] = (ore_raw_token) { .id = i % 2 ? 4 : 5, .step = i * 10, .p = 0.95f };
    CHECK(ore_gap_candidate(&m, phrase, 8, 90), "a sustained phrase can fill a long omission");
    CHECK(!ore_gap_candidate(&m, phrase, 2, 90), "a few words do not explain a long gap");
    CHECK(!ore_gap_candidate(&m, phrase, 8, 180), "speech must cover the gap");
    CHECK(!ore_gap_candidate(&m, phrase, 8, 70), "never insert a word on the next neighbour");
    CHECK(ore_gap_candidate(&m, phrase, 3, 30), "three words fill a stretch of two seconds");
    CHECK(!ore_gap_candidate(&m, phrase, 2, 15), "two words never do");
    CHECK(!ore_gap_candidate(&m, phrase, 4, 60), "a longer stretch needs a word a second");
    phrase[0].id = 1;
    CHECK(!ore_gap_candidate(&m, phrase, 8, 90), "do not splice a partial word");
    phrase[0].id = 5;
    for (int i = 0; i < 8; ++i) phrase[i].p = 0.4f;
    CHECK(!ore_gap_candidate(&m, phrase, 8, 90), "weak words do not establish a missing phrase");
    for (int i = 0; i < 8; ++i) {
        phrase[i].p = 0.99f;
        phrase[i].step = i < 4 ? 1 : 80;
    }
    CHECK(!ore_gap_candidate(&m, phrase, 8, 90), "two bursts are not sustained speech");

    // One voice is nearly still between its syllables. A second one that talks
    // on through those moments makes it a crowd.
    enum { RATE = 16000, VOICE = 3 * RATE };
    float * voice = (float *) malloc(sizeof(float) * VOICE);
    CHECK(voice != NULL, "out of memory");
    for (int i = 0; i < VOICE; ++i) voice[i] = (i / (RATE / 10) % 3 ? 0.1f : 0.002f) * (i % 2 ? 1.0f : -1.0f);
    CHECK(ore_clear_voice(voice, VOICE, 0, VOICE, RATE), "one voice with its pauses is clear");
    for (int i = 0; i < VOICE; ++i) voice[i] *= 0.01f;
    CHECK(ore_clear_voice(voice, VOICE, 0, VOICE, RATE), "a quiet voice is as clear as a loud one");
    for (int i = 0; i < RATE; ++i) voice[i] *= 100.0f;
    CHECK(ore_clear_voice(voice, VOICE, 0, RATE, RATE) && !ore_clear_voice(voice, VOICE, RATE, VOICE, RATE),
          "a voice far quieter than the one beside it is somebody else");
    for (int i = 0; i < VOICE; ++i) voice[i] = (i / (RATE / 10) % 3 ? 0.1f : 0.04f) * (i % 2 ? 1.0f : -1.0f);
    CHECK(!ore_clear_voice(voice, VOICE, 0, VOICE, RATE), "voices that fill each other's pauses are a crowd");
    memset(voice, 0, sizeof(float) * VOICE);
    CHECK(!ore_clear_voice(voice, VOICE, 0, VOICE, RATE) && !ore_clear_voice(voice, VOICE, 0, RATE / 10, RATE), "no sound is no voice");
    CHECK(ore_passage_edge(0, 9, 0.0, 10 * RATE, RATE) && ore_passage_edge(9, 9, 0.0, 10 * RATE, RATE),
          "a passage hides where a piece starts or ends");
    CHECK(!ore_passage_edge(4, 9, 0.0, 10 * RATE, RATE), "between two words of the speaker somebody else speaks");
    CHECK(!ore_passage_edge(0, 9, 0.0, 9 * RATE, RATE) && ore_passage_edge(0, 9, 24000.0, 9 * RATE, RATE),
          "a short recording is left alone, the short last piece of a long one is not");
    free(voice);

    ore_raw_token burst[7];
    for (int i = 0; i < 7; ++i) burst[i] = (ore_raw_token) { .id = 4, .step = 169, .duration = 0 };
    CHECK(ore_has_tail_burst(&m, burst, 7, 174), "seven words in a terminal frame need another pass");
    CHECK(!ore_has_tail_burst(&m, burst, 7, 190), "an earlier frame must not trigger a tail retry");
    CHECK(!ore_has_tail_burst(&m, burst, 5, 174), "a short utterance without an earlier frame keeps its result");
    burst[0].step = 164;
    burst[0].duration = 4;
    CHECK(ore_has_tail_burst(&m, burst, 4, 174), "three final words with no time after a real word need a retry");
    CHECK(!ore_has_tail_burst(&m, burst, 3, 174), "a final pair does not trigger a retry");
    burst[4].step = 170;
    CHECK(!ore_has_tail_burst(&m, burst, 5, 174), "a later token rules out a short terminal burst");
    burst[4].step = 169;
    burst[4].duration = 1;
    CHECK(!ore_has_tail_burst(&m, burst, 5, 174), "a final frame with duration is not a short terminal burst");
    for (int i = 0; i < 7; ++i) burst[i] = (ore_raw_token) { .id = 4, .step = 169, .duration = 0 };
    for (int i = 0; i < 7; ++i) burst[i].id = 1;
    CHECK(!ore_has_tail_burst(&m, burst, 7, 174), "one word in many pieces is not a burst");
    for (int i = 0; i < 7; ++i) burst[i] = (ore_raw_token) { .id = 4, .step = 167 + i, .duration = 0 };
    CHECK(!ore_has_tail_burst(&m, burst, 7, 174), "repeated words at different times are speech");

    // "apple badw apple.": the last two words stand on one step and last nothing.
    enum { MARK = 2 };
    const ore_raw_token cut_off[5] = {
        { .id = 4, .step = 160, .duration = 3, .p = 0.99f },    { .id = 5, .step = 169, .duration = 0, .p = 0.4f },
        { .id = 1, .step = 169, .duration = 0, .p = 0.9f },     { .id = 4, .step = 169, .duration = 0, .p = 0.5f },
        { .id = MARK, .step = 170, .duration = 0, .p = 0.4f },
    };
    ore_raw_token tail[5];
    pieces[MARK] = ".";
    plen[MARK]   = 1;
    memcpy(tail, cut_off, sizeof tail);
    CHECK(ore_drop_timeless_tail(&m, tail, 5) == 2 && tail[0].id == 4 && tail[1].id == MARK,
          "unsure words that last no time are not speech, and the mark stays");
    memcpy(tail, cut_off, sizeof tail);
    tail[1].p = tail[2].p = 1.0f;
    CHECK(ore_drop_timeless_tail(&m, tail, 5) == 4 && tail[2].id == 1 && tail[3].id == MARK, "a sure word before them stays");
    memcpy(tail, cut_off, sizeof tail);
    tail[1].p = tail[2].p = tail[3].p = 1.0f;
    CHECK(ore_drop_timeless_tail(&m, tail, 5) == 5, "sure words stay, whatever the mark behind them weighs");
    memcpy(tail, cut_off, sizeof tail);
    tail[0].id = MARK;
    CHECK(ore_drop_timeless_tail(&m, tail, 5) == 1, "a text never ends in two marks");
    memcpy(tail, cut_off, sizeof tail);
    tail[2].duration = 1;
    CHECK(ore_drop_timeless_tail(&m, tail, 5) == 4 && tail[2].id == 1, "a word that takes time stays");
    memcpy(tail, cut_off, sizeof tail);
    tail[1].step = tail[2].step = 168;
    CHECK(ore_drop_timeless_tail(&m, tail, 5) == 4 && tail[2].id == 1, "a word on an earlier step stays");
    for (int i = 0; i < 5; ++i) tail[i] = (ore_raw_token) { .id = 4, .step = 169, .duration = 0, .p = 0.4f };
    CHECK(ore_drop_timeless_tail(&m, tail, 5) == 1, "a take never loses its first word to this");
    CHECK(ore_drop_timeless_tail(&m, tail, 1) == 1 && ore_drop_timeless_tail(&m, tail, 0) == 0, "one word or none stays");
    pieces[MARK] = "en";
    plen[MARK]   = 2;

    float * zero_embed = (float *) calloc((size_t) NT * H, sizeof(float));
    float * zero_wx    = (float *) calloc((size_t) 4 * H * H, sizeof(float));
    float * zero_wh    = (float *) calloc((size_t) 4 * H * H, sizeof(float));
    float * zero_lb    = (float *) calloc((size_t) 4 * H, sizeof(float));
    float * zero_pw    = (float *) calloc((size_t) JH * H, sizeof(float));
    float * zero_pb    = (float *) calloc((size_t) JH, sizeof(float));
    float * eye_ow     = (float *) calloc((size_t) JH * JH, sizeof(float));
    float * zero_ob    = (float *) calloc((size_t) JH, sizeof(float));
    for (int i = 0; i < JH; ++i) eye_ow[i * JH + i] = 1.0f;

    m.embed.f32      = zero_embed;
    m.lstm_wx[0].f32 = zero_wx;
    m.lstm_wh[0].f32 = zero_wh;
    m.lstm_b         = zero_lb;
    m.pred_w.f32     = zero_pw;
    m.pred_b         = zero_pb;
    m.out_w.f32      = eye_ow;
    m.out_b          = zero_ob;

    struct ore_session s;
    memset(&s, 0, sizeof s);
    s.m          = &m;
    s.k          = &ore_kernels_generic;
    s.n_threads  = 1;
    s.beam_width = 1;

    // 1. First-piece bonus rescues "Qwen" ("▁Q" + "w" + "en") when "▁Qu" is slightly ahead
    //    on frame 0 (9.0 vs 7.5), and acoustic verification accepts it.
    const char * vocab[] = { "Qwen" };
    CHECK(ore_session_set_vocabulary(&s, vocab, 1) == ORE_OK, "boost: set vocabulary failed");

    float proj[4 * JH];
    memset(proj, 0, sizeof proj);
    // Frame 0: "▁Qu" (9.0) slightly ahead of "▁Q" (7.5); blank low (1.0); dur=1.
    proj[0 * JH + 3] = 9.0f;
    proj[0 * JH + 0] = 7.5f;
    proj[0 * JH + 6] = 1.0f;
    proj[0 * JH + NT + 1] = 10.0f;
    // Frame 1: "w" (8.5) strongly supported; dur=1.
    proj[1 * JH + 1] = 8.5f;
    proj[1 * JH + 6] = 1.0f;
    proj[1 * JH + NT + 1] = 10.0f;
    // Frame 2: "en" (9.0) strongly supported; dur=1.
    proj[2 * JH + 2] = 9.0f;
    proj[2 * JH + 6] = 1.0f;
    proj[2 * JH + NT + 1] = 10.0f;
    // Frame 3: blank (10.0); dur=1.
    proj[3 * JH + 6] = 10.0f;
    proj[3 * JH + NT + 1] = 10.0f;

    s.dec.ext_enc_proj = proj;
    CHECK(ore_decode(&s, NULL, 4, ORE_SCAN_FRAGMENT), "boost: first-piece rescue decode failed");
    CHECK(s.dec.n_raw == 3 && s.dec.raw[0].id == 0 && s.dec.raw[1].id == 1 && s.dec.raw[2].id == 2,
          "boost: expected [0,1,2] ('Qwen'), got n=%d [%d,%d,%d]", s.dec.n_raw,
          s.dec.n_raw > 0 ? s.dec.raw[0].id : -1,
          s.dec.n_raw > 1 ? s.dec.raw[1].id : -1,
          s.dec.n_raw > 2 ? s.dec.raw[2].id : -1);

    // 1b. The second look at a missing passage keeps a taught word's spelling,
    //     as the first pass does.
    CHECK(ore_decode_gap(&s, 0, 4, 0.0f) && s.dec.n_raw == 3 && s.dec.raw[0].id == 0 && s.dec.raw[1].id == 1 &&
              s.dec.raw[2].id == 2,
          "boost: the gap look lost the taught spelling, got n=%d first=%d", s.dec.n_raw,
          s.dec.n_raw > 0 ? s.dec.raw[0].id : -1);

    // 2. ore_score_span scores "Qwen" much higher than "Quen" on frames where "w" is strong.
    float sc_qwen = -999.0f, sc_quen = -999.0f;
    CHECK(ore_score_span(&s, "Qwen", 0, 240, &sc_qwen) == ORE_OK, "span: score 'Qwen' failed");
    CHECK(ore_score_span(&s, "Quen", 0, 240, &sc_quen) == ORE_OK, "span: score 'Quen' failed");
    CHECK(sc_qwen > sc_quen + 0.5f, "span: expected Qwen (%.3f) > Quen (%.3f)", sc_qwen, sc_quen);
    CHECK(ore_score_span(&s, "unknown_xyz", 0, 240, &sc_quen) == ORE_ERR_INVALID,
          "span: unwritable text should return ORE_ERR_INVALID");
    // Very large t1_ms (e.g. INT64_MAX) must clamp cleanly to the last frame without float-to-int overflow.
    {
        float sc_full = -999.0f, sc_huge = -999.0f;
        CHECK(ore_score_span(&s, "Qwen", 0, 320, &sc_full) == ORE_OK, "span: full clip score failed");
        CHECK(ore_score_span(&s, "Qwen", 0, INT64_MAX, &sc_huge) == ORE_OK && sc_huge == sc_full,
              "span: INT64_MAX t1_ms failed or differed from full clip (%.3f vs %.3f)", sc_huge, sc_full);
    }
    {
        // Against every path written out, over frames where most texts are far
        // off: a stretch of blanks and other words. The predictor is silent
        // here, so a frame's logits are its projection.
        enum { FRAMES = 60 };
        float * far_proj = (float *) calloc((size_t) FRAMES * JH, sizeof(float));
        for (int t = 0; t < FRAMES; ++t) {
            memcpy(far_proj + t * JH, proj + (t % 7 < 3 ? t % 7 : 3) * JH, JH * sizeof(float));
            far_proj[t * JH + 4] = (float) (t % 5) * 3.0f;
        }
        s.dec.last_proj = far_proj;
        s.dec.last_T    = FRAMES;
        s.dec.n_raw     = 0;
        static const struct {
            const char * text;
            int          ids[6], n;
        } texts[] = {
            { "Qwen", { 0, 1, 2 }, 3 },         { "Quen", { 3, 2 }, 2 },
            { "Qwen Quen", { 0, 1, 2, 3, 2 }, 5 }, { "Qwen", { 0, 1, 2 }, 3 },
            { "Quen Quen", { 3, 2, 3, 2 }, 4 },    { "Qwen Qwen", { 0, 1, 2, 0, 1, 2 }, 6 },
        };
        float together[6];
        for (int i = 0; i < 6; ++i) {
            CHECK(ore_score_span(&s, texts[i].text, 0, FRAMES * 80, &together[i]) == ORE_OK, "span: '%s' has no score",
                  texts[i].text);
        }
        for (int i = 0; i < 6; ++i) {
            double dp[FRAMES + 1][7];
            for (int t = 0; t <= FRAMES; ++t) {
                for (int u = 0; u < 7; ++u) dp[t][u] = 0.0;
            }
            dp[0][0] = 1.0;
            for (int t = 0; t < FRAMES; ++t) {
                double pieces_sum = 0.0, dur_sum = 0.0, p[JH];
                for (int j = 0; j < JH; ++j) p[j] = exp((double) far_proj[t * JH + j]);
                for (int j = 0; j < NT; ++j) pieces_sum += p[j];
                for (int j = 0; j < m.n_dur; ++j) dur_sum += p[NT + j];
                for (int u = 0; u <= texts[i].n; ++u) {
                    for (int j = 0; j < m.n_dur; ++j) {
                        const double here = dp[t][u] * p[NT + j] / dur_sum;
                        const int    dur  = m.durations[j], wait = dur ? dur : 1;
                        dp[ORE_MIN(FRAMES, t + wait)][u] += here * p[m.blank_id] / pieces_sum;
                        if (u < texts[i].n) {
                            dp[ORE_MIN(FRAMES, t + dur)][u + 1] += here * p[texts[i].ids[u]] / pieces_sum;
                        }
                    }
                }
            }
            const double whole = log(dp[FRAMES][texts[i].n]) / FRAMES;
            CHECK(fabs(whole - together[i]) < 1e-5, "span: '%s' scores %.7f, all paths %.7f", texts[i].text, together[i],
                  whole);
            float alone = 0.0f;
            s.dec.span_n = 0;
            CHECK(ore_score_span(&s, texts[i].text, 0, FRAMES * 80, &alone) == ORE_OK && alone == together[i],
                  "span: '%s' scores %.7f after others, %.7f alone", texts[i].text, together[i], alone);
        }
        // Long texts too: the room grows while there is something to keep, and past
        // its limit everything is asked again. Neither changes an answer.
        {
            enum { TEXTS = 14, WORDS = 40 };
            char  text[TEXTS][5 * WORDS];
            float in_a_row[TEXTS];
            int   most = 0, began_again = 0;
            s.dec.span_n = 0;
            for (int i = 0; i < TEXTS; ++i) {
                for (int w = 0; w < WORDS; ++w) {
                    memcpy(text[i] + 5 * w, (w < 4 && i >> w & 1) || (w == 39 && i % 3) ? "Quen " : "Qwen ", 5);
                }
                text[i][5 * WORDS - 1] = 0;
                const int had          = s.dec.span_n;
                CHECK(ore_score_span(&s, text[i], 0, FRAMES * 80, &in_a_row[i]) == ORE_OK, "span: long text %d has no score", i);
                began_again += s.dec.span_n < had;
                most = ORE_MAX(most, s.dec.span_n);
            }
            CHECK(most > 900 && most <= 1024 && began_again == 1, "span: %d columns at most, begun again %d times", most,
                  began_again);
            for (int i = 0; i < TEXTS; ++i) {
                float alone  = 0.0f;
                s.dec.span_n = 0;
                CHECK(ore_score_span(&s, text[i], 0, FRAMES * 80, &alone) == ORE_OK && alone == in_a_row[i],
                      "span: long text %d scores %.7f after others, %.7f alone", i, in_a_row[i], alone);
            }
        }
        // Other frames of the same length are not taken for these.
        float before = 0.0f, after = 0.0f;
        CHECK(ore_score_span(&s, "Qwen", 0, 800, &before) == ORE_OK, "span: no score for the first ten frames");
        for (int j = 0; j < JH; ++j) far_proj[4 * JH + j] += j == 1 ? 6.0f : 0.0f;
        CHECK(ore_score_span(&s, "Qwen", 0, 800, &after) == ORE_OK && after != before, "span: an old answer for new frames");
        s.dec.last_proj = NULL;
        s.dec.last_T    = 0;
        free(far_proj);
    }

    // 1c. With the voice lock on, a second look is checked against the same
    //     look without taught words. "apple" exists only under the onset bias;
    //     checking against a plain first pass threw it away for anyone with a
    //     taught word. Without the lock the stricter check stays.
    {
        float look[8 * JH];
        memset(look, 0, sizeof look);
        for (int t = 0; t < 8; ++t) look[t * JH + NT + 1] = 10.0f;
        look[0 * JH + 4] = 8.0f;  // "▁apple", just under blank
        look[0 * JH + 6] = 8.5f;
        look[1 * JH + 3] = 9.0f;  // "▁Qu" ahead of "▁Q": the taught word steers it
        look[1 * JH + 0] = 7.5f;
        look[1 * JH + 6] = 1.0f;
        look[2 * JH + 1] = 8.5f;
        look[2 * JH + 6] = 1.0f;
        look[3 * JH + 2] = 9.0f;
        look[3 * JH + 6] = 1.0f;
        for (int t = 4; t < 8; ++t) look[t * JH + 6] = 10.0f;
        s.dec.ext_enc_proj = look;
        s.has_owner        = 1;
        CHECK(ore_decode_onset_rescue(&s, NULL, 8, 0.8f, 1), "boost: onset look failed");
        CHECK(s.dec.n_raw == 4 && s.dec.raw[0].id == 4 && s.dec.raw[1].id == 0,
              "boost: the onset look lost its first word or the taught spelling, got n=%d [%d,%d]", s.dec.n_raw,
              s.dec.n_raw > 0 ? s.dec.raw[0].id : -1, s.dec.n_raw > 1 ? s.dec.raw[1].id : -1);
        s.has_owner = 0;
        CHECK(ore_decode_onset_rescue(&s, NULL, 8, 0.8f, 1), "boost: unlocked onset look failed");
        CHECK(s.dec.n_raw < 4 || s.dec.raw[0].id != 4,
              "boost: without the voice lock the onset look skipped the strict check (n=%d)", s.dec.n_raw);
        // A pushed look at a gap is checked against the same pushed look, or
        // everyone with a taught word would lose the passage again.
        CHECK(ore_decode_gap(&s, 0, 8, 0.8f) && s.dec.n_raw == 4 && s.dec.raw[0].id == 4 && s.dec.raw[1].id == 0,
              "boost: the pushed gap look lost its first word or the taught spelling (n=%d)", s.dec.n_raw);
        // A completed but rejected spelling must not take "apple" away either.
        look[2 * JH + 2] = look[3 * JH + 1] = 13.0f;
        CHECK(ore_decode_onset_rescue(&s, NULL, 8, 0.8f, 1) && s.dec.n_raw == 4 &&
                  s.dec.raw[0].id == 4 && s.dec.raw[1].id == 3,
              "boost: a rejected name erased the recovered first word");
        s.dec.ext_enc_proj = proj;
    }

    // The first pass jumps to "Q". The second look tries to insert "Q"
    // earlier, fails the sound check and retries without the dictionary.
    // "Qu bad Q" recovers leading words. "Qu bad" loses the taught reply.
    {
        extern ore_session * ore_session_open_kernels(const ore_model *, int, const char *);
        const char * terms[] = { "Q" };
        float pcm[5 * 1280], look[5 * JH] = { 0 };
        for (int i = 0; i < 5 * 1280; ++i) pcm[i] = i < 1280 ? 0.001f : 0.1f;
        look[6] = look[NT + 4] = 10.f;
        look[JH + 3] = 9.f;
        look[JH] = 7.5f;
        look[JH + 6] = look[JH + NT + 1] = 10.f;
        look[2 * JH + 5] = 10.f;
        look[4 * JH] = look[4 * JH + NT + 1] = 10.f;
        for (int skip = 2; skip <= 3; ++skip) {
            ore_session * r = ore_session_open_kernels(&m, 1, "generic");
            CHECK(r && ore_session_set_vocabulary(r, terms, 1) == ORE_OK && ore_trie_term_count(r->dec.boost) == 1,
                  "boost: set reply failed");
            if (!r) break;
            look[2 * JH + NT + 2] = skip == 2 ? 10.f : 0.f;
            look[2 * JH + NT + 3] = skip == 3 ? 10.f : 0.f;
            r->dec.ext_enc_proj = look;
            r->enc_loaded_T = 5;
            r->enc_loaded_pcm = pcm;
            r->enc_loaded_samples = 5 * 1280;
            CHECK(ore_session_decode_loaded(r) == ORE_OK &&
                      !strcmp(ore_text(r), skip == 2 ? "Qu bad Q" : "Q"),
                  "boost: the leading retry lost words (skip %d, got '%s')", skip, ore_text(r));
            ore_session_close(r);
        }
    }

    // 3. Silence safety: first-piece bonus must NEVER override blank.
    memset(proj, 0, sizeof proj);
    for (int t = 0; t < 4; ++t) {
        proj[t * JH + 0]      = 7.0f;  // "▁Q" right below blank
        proj[t * JH + 6]      = 9.0f;  // blank wins
        proj[t * JH + NT + 1] = 10.0f;
    }
    s.dec.ext_enc_proj = proj;
    CHECK(ore_decode(&s, NULL, 4, ORE_SCAN_FRAGMENT), "boost: silence decode failed");
    CHECK(s.dec.n_raw == 0, "boost: silence emitted %d tokens (expected 0)", s.dec.n_raw);

    // 4. Abandoned first-piece prefix reverts cleanly (never corrupts "▁Qu"+"▁apple").
    memset(proj, 0, sizeof proj);
    proj[0 * JH + 3] = 9.0f;  // "▁Qu"
    proj[0 * JH + 0] = 7.5f;  // "▁Q" (would win first-piece boost)
    proj[0 * JH + 6] = 1.0f;
    proj[0 * JH + NT + 1] = 10.0f;
    proj[1 * JH + 4] = 10.0f; // "▁apple" (abandons "Qwen"!)
    proj[1 * JH + 6] = 1.0f;
    proj[1 * JH + NT + 1] = 10.0f;
    proj[2 * JH + 6] = 10.0f;
    proj[2 * JH + NT + 1] = 10.0f;
    s.dec.ext_enc_proj = proj;
    CHECK(ore_decode(&s, NULL, 3, ORE_SCAN_FRAGMENT), "boost: abandoned prefix decode failed");
    CHECK(s.dec.n_raw == 2 && s.dec.raw[0].id == 3 && s.dec.raw[1].id == 4,
          "boost: abandoned prefix was not reverted (got n=%d [%d,%d])", s.dec.n_raw,
          s.dec.n_raw > 0 ? s.dec.raw[0].id : -1,
          s.dec.n_raw > 1 ? s.dec.raw[1].id : -1);

    // A long blank skips the onset. The one-frame scan finds "Qu", but the
    // dictionary starts "Qwen" and abandons it. Keep what that scan heard.
    memcpy(proj + JH, proj, JH * sizeof(float));
    memset(proj, 0, JH * sizeof(float));
    proj[6]      = 10.0f;
    proj[NT + 3] = 10.0f;
    CHECK(ore_decode(&s, NULL, 3, ORE_SCAN_NONE) && s.dec.n_raw == 0, "boost: expected a skipped onset");
    CHECK(ore_decode(&s, NULL, 3, ORE_SCAN_FRAGMENT) && s.dec.n_raw == 1 && s.dec.raw[0].id == 3 &&
              s.dec.raw[0].step == 1,
          "boost: an abandoned name erased the fragment");

    // Here only the push at the start of the rescue finds the same word.
    proj[JH + 6] = 9.5f;
    CHECK(ore_decode_onset_rescue(&s, NULL, 3, 0.f, 1) && s.dec.n_raw == 0, "boost: silence should win without a push");
    CHECK(ore_decode_onset_rescue(&s, NULL, 3, 0.8f, 1) && s.dec.n_raw == 1 && s.dec.raw[0].id == 3 &&
              s.dec.raw[0].step == 1,
          "boost: an abandoned name erased the words found with a push");

    // "Qu" ends the word. Only the boosted "Q" repeats on this frame and
    // triggers a beam search whose best path is blank.
    zero_embed[3 * H]  = 4.f;
    zero_wx[2 * H * H] = 1.f;
    zero_pw[6 * H]     = 6.f;
    proj[0] = 7.5f;
    proj[3] = 9.f;
    proj[6] = 8.9f;
    proj[NT + 3] = 0.f;
    proj[NT] = 10.f;
    CHECK(ore_decode(&s, NULL, 1, ORE_SCAN_NONE) && s.dec.n_raw == 1 && s.dec.raw[0].id == 3,
          "boost: a stalled name erased the plain word");
    zero_embed[3 * H] = zero_wx[2 * H * H] = zero_pw[6 * H] = 0.f;

    // 4b. Multi-piece taught name spanning 6 frames (total gap ~-5.4 nats =
    //     -0.90/frame, matching real homophones like "Tori," -> "Tauri,") is
    //     accepted, while an acoustically mismatched override (< -1.1/frame or
    //     < -7.5 total) is rejected.
    {
        float proj8[8 * JH];
        memset(proj8, 0, sizeof proj8);
        // Frame 0 (dur=2 -> [0..2)): "▁Qu" (9.0) vs "▁Q" (7.2) -> -1.8 gap
        proj8[0 * JH + 3] = 9.0f; proj8[0 * JH + 0] = 7.2f; proj8[0 * JH + 6] = 1.0f; proj8[0 * JH + NT + 2] = 10.0f;
        proj8[1 * JH + 6] = 10.0f; proj8[1 * JH + NT + 1] = 10.0f;
        // Frame 2 (dur=2 -> [2..4)): "en" (9.0) vs "w" (7.2) -> -1.8 gap
        proj8[2 * JH + 2] = 9.0f; proj8[2 * JH + 1] = 7.2f; proj8[2 * JH + 6] = 1.0f; proj8[2 * JH + NT + 2] = 10.0f;
        proj8[3 * JH + 6] = 10.0f; proj8[3 * JH + NT + 1] = 10.0f;
        // Frame 4 (dur=2 -> [4..6)): "w" (9.0) vs "en" (7.2) -> -1.8 gap (total ~-5.4, -0.90/frame over 6 frames)
        proj8[4 * JH + 1] = 9.0f; proj8[4 * JH + 2] = 7.2f; proj8[4 * JH + 6] = 1.0f; proj8[4 * JH + NT + 2] = 10.0f;
        proj8[5 * JH + 6] = 10.0f; proj8[5 * JH + NT + 1] = 10.0f;
        proj8[6 * JH + 6] = 10.0f; proj8[6 * JH + NT + 1] = 10.0f;
        proj8[7 * JH + 6] = 10.0f; proj8[7 * JH + NT + 1] = 10.0f;
        s.dec.ext_enc_proj = proj8;
        CHECK(ore_decode(&s, NULL, 8, ORE_SCAN_FRAGMENT), "boost: multi-piece homophone decode failed");
        CHECK(s.dec.n_raw == 3 && s.dec.raw[0].id == 0 && s.dec.raw[1].id == 1 && s.dec.raw[2].id == 2,
              "boost: expected accepted homophone [0,1,2], got n=%d [%d,%d,%d]", s.dec.n_raw,
              s.dec.n_raw > 0 ? s.dec.raw[0].id : -1,
              s.dec.n_raw > 1 ? s.dec.raw[1].id : -1,
              s.dec.n_raw > 2 ? s.dec.raw[2].id : -1);

        // Now make frames 0, 2, 4 disagree strongly (~-10.5 total < -7.5, -1.75/frame < -1.1): must revert!
        proj8[0 * JH + 0] = 6.0f; proj8[0 * JH + 3] = 9.5f;
        proj8[2 * JH + 1] = 6.0f; proj8[2 * JH + 2] = 9.5f;
        proj8[4 * JH + 2] = 6.0f; proj8[4 * JH + 1] = 9.5f;
        CHECK(ore_decode(&s, NULL, 8, ORE_SCAN_FRAGMENT), "boost: mismatched override decode failed");
        CHECK(s.dec.n_raw >= 1 && s.dec.raw[0].id == 3,
              "boost: mismatched override was not rejected (got n=%d first=%d)", s.dec.n_raw,
              s.dec.n_raw > 0 ? s.dec.raw[0].id : -1);
    }

    // 5. Beam search default token_reward == 0.0f must NOT hallucinate tokens
    //    that trail blank by -0.2 nats (no per-token bribe on bystander/noise frames).
    CHECK(ore_session_set_vocabulary(&s, NULL, 0) == ORE_OK, "beam: clear vocabulary failed");
    s.beam_width = 4;
    memset(proj, 0, sizeof proj);
    proj[0 * JH + 0] = 9.0f; proj[0 * JH + 6] = 7.0f; proj[0 * JH + NT + 1] = 10.0f;
    proj[1 * JH + 1] = 8.2f; proj[1 * JH + 6] = 8.4f; proj[1 * JH + NT + 1] = 10.0f;
    proj[2 * JH + 2] = 8.2f; proj[2 * JH + 6] = 8.4f; proj[2 * JH + NT + 1] = 10.0f;
    s.dec.ext_enc_proj = proj;
    CHECK(ore_decode(&s, NULL, 3, ORE_SCAN_NONE), "beam: default token_reward=0 decode failed");
    CHECK(s.dec.n_raw == 1 && s.dec.raw[0].id == 0,
          "beam: default token_reward=0 must not hallucinate -0.2-nat tokens over blank; expected [0], got n=%d [%d,%d,%d]",
          s.dec.n_raw,
          s.dec.n_raw > 0 ? s.dec.raw[0].id : -1,
          s.dec.n_raw > 1 ? s.dec.raw[1].id : -1,
          s.dec.n_raw > 2 ? s.dec.raw[2].id : -1);

    // Pure near-blank clip (every frame trails blank by -0.2 nats): must emit 0 tokens at default reward 0.0.
    proj[0 * JH + 0] = 8.2f; proj[0 * JH + 6] = 8.4f; proj[0 * JH + NT + 1] = 10.0f;
    CHECK(ore_decode(&s, NULL, 3, ORE_SCAN_NONE), "beam: pure near-blank decode failed");
    CHECK(s.dec.n_raw == 0,
          "beam: default token_reward=0 hallucinated %d tokens on near-blank frames", s.dec.n_raw);

    // Opt-in positive token_reward (+0.35 nats/tok) still overrides -0.2-nat trailing frames when requested.
    proj[0 * JH + 0] = 9.0f; proj[0 * JH + 6] = 7.0f;
    ore_session_set_token_reward(&s, 0.35f);
    CHECK(ore_decode(&s, NULL, 3, ORE_SCAN_NONE), "beam: opt-in token_reward=0.35 decode failed");
    CHECK(s.dec.n_raw == 3 && s.dec.raw[0].id == 0 && s.dec.raw[1].id == 1 && s.dec.raw[2].id == 2,
          "beam: opt-in token_reward=0.35 expected [0,1,2], got %d", s.dec.n_raw);
    ore_session_set_token_reward(&s, 99.0f);
    CHECK(fabsf(s.token_reward - 2.0f) < 1e-6f, "beam: token_reward upper clamp failed");
    ore_session_set_token_reward(&s, NAN);
    CHECK(s.token_reward == 0.0f, "beam: token_reward NaN reset failed");

    // 6. A model that writes е for ё still knows a name taught with ё: it is
    //    hinted, and scored exactly like the same name with е.
    const char * cyrillic[] = { "▁П", "е", "тр", "▁Пи", "▁Е", "ль" };
    for (int i = 0; i < 6; ++i) {
        pieces[i] = cyrillic[i];
        plen[i]   = (uint32_t) strlen(cyrillic[i]);
    }
    free(s.dec.pm_slot);
    s.dec.pm_slot = NULL;
    s.beam_width  = 1;
    memset(proj, 0, sizeof proj);
    proj[0 * JH + 3] = 9.0f; proj[0 * JH + 0] = 7.5f; proj[0 * JH + 6] = 1.0f; proj[0 * JH + NT + 1] = 10.0f;
    proj[1 * JH + 1] = 8.5f; proj[1 * JH + 6] = 1.0f; proj[1 * JH + NT + 1] = 10.0f;
    proj[2 * JH + 2] = 9.0f; proj[2 * JH + 6] = 1.0f; proj[2 * JH + NT + 1] = 10.0f;
    proj[3 * JH + 6] = 10.0f; proj[3 * JH + NT + 1] = 10.0f;
    const char * with_yo[] = { "Пётр" };
    CHECK(ore_session_set_vocabulary(&s, with_yo, 1) == ORE_OK, "yo: set vocabulary failed");
    CHECK(ore_decode(&s, NULL, 4, ORE_SCAN_FRAGMENT), "yo: decode failed");
    CHECK(s.dec.n_raw == 3 && s.dec.raw[0].id == 0 && s.dec.raw[1].id == 1 && s.dec.raw[2].id == 2,
          "yo: the taught name wasn't hinted, got n=%d first=%d", s.dec.n_raw,
          s.dec.n_raw > 0 ? s.dec.raw[0].id : -1);
    const char * const pairs[][2] = { { "Пётр", "Петр" }, { "Ёль", "Ель" } };
    for (int i = 0; i < 2; ++i) {
        float yo = -1.0f, ye = -2.0f;
        CHECK(ore_score_span(&s, pairs[i][0], 0, 240, &yo) == ORE_OK, "yo: %s has no score", pairs[i][0]);
        CHECK(ore_score_span(&s, pairs[i][1], 0, 240, &ye) == ORE_OK, "yo: %s has no score", pairs[i][1]);
        CHECK(yo == ye, "yo: %s scores %.3f, %s %.3f", pairs[i][0], yo, pairs[i][1], ye);
    }

    // Invalid non-UTF-8 bytes in vocabulary must not expand and overflow stack buffers.
    {
        char bad_utf8[250];
        memset(bad_utf8, 0xFF, 249);
        bad_utf8[249] = '\0';
        const char * bad_list[] = { bad_utf8 };
        CHECK(ore_session_set_vocabulary(&s, bad_list, 1) == ORE_OK, "bad_utf8: set_vocabulary failed");
        ore_vocab_entry bad_w = { bad_utf8, ORE_VOCAB_TIER_USER, 1.0f };
        CHECK(ore_session_set_vocabulary_weighted(&s, &bad_w, 1) == ORE_OK, "bad_utf8: set_vocabulary_weighted failed");
    }

    ore_boost_free(s.dec.boost);
    free(s.dec.pm_slot);
    ore_qact_free(&s.dec.span_qact);
    ore_span_free(&s.dec);
    ore_buf * dbuf[] = { &s.dec.enc_proj, &s.dec.pred_proj, &s.dec.state,       &s.dec.logits,     &s.dec.probs,
                         &s.dec.boosted,  &s.dec.gates,     &s.dec.recur,       &s.dec.act,        &s.dec.x,
                         &s.dec.span_act, &s.dec.span_log,  &s.dec.span_pre_hc, &s.dec.span_pre_p0 };
    for (size_t i = 0; i < sizeof(dbuf) / sizeof(dbuf[0]); ++i) ore_free(dbuf[i]->p);
    free(s.dec.raw);
    free(zero_embed);
    free(zero_wx);
    free(zero_wh);
    free(zero_lb);
    free(zero_pw);
    free(zero_pb);
    free(eye_ow);
    free(zero_ob);
}

static void test_languages(void) {
    // One word a frame, every logit chosen by hand: how much likelier the first
    // reading is than the second one is then the difference of two numbers.
    enum { H = 4, L = 1, JH = 16, NT = 11, ND = 5 };
    enum { DVA, DVA_RU, PET, PET_CS, TIY_UK, TIY_NO, TOY, THREE, DVA_EL, C, BLANK };
    const char * pieces[NT] = { "▁dva", "▁два", "▁pet", "▁pět", "▁тій", "▁тыі", "▁той", "▁3", "▁δύο", "▁C", "<blank>" };
    uint32_t     plen[NT];
    uint8_t      ptype[NT];
    for (int i = 0; i < NT; ++i) {
        plen[i]  = (uint32_t) strlen(pieces[i]);
        ptype[i] = i == BLANK ? 3 : 1;
    }
    struct ore_model m;
    memset(&m, 0, sizeof m);
    m.pred_hidden     = H;
    m.pred_layers     = L;
    m.joint_hidden    = JH;
    m.n_token_cls     = NT;
    m.blank_id        = BLANK;
    m.n_dur           = ND;
    m.joint_n         = NT + ND;
    m.max_symbols     = 10;
    m.mel.sample_rate = 16000;
    m.mel.hop_length  = 160;
    m.vocab.n_tokens  = NT;
    m.vocab.piece     = pieces;
    m.vocab.piece_len = plen;
    m.vocab.type      = ptype;
    m.vocab.unk_id    = -1;
    for (int i = 0; i < ND; ++i) m.durations[i] = i;
    float * zero = (float *) calloc((size_t) NT * JH * JH, sizeof(float));
    float * eye  = (float *) calloc((size_t) JH * JH, sizeof(float));
    for (int i = 0; i < JH; ++i) eye[i * JH + i] = 1.0f;
    m.embed.f32 = m.lstm_wx[0].f32 = m.lstm_wh[0].f32 = m.pred_w.f32 = zero;
    m.lstm_b = m.pred_b = m.out_b = zero;
    m.out_w.f32                   = eye;

    struct ore_session s;
    memset(&s, 0, sizeof s);
    s.m          = &m;
    s.k          = &ore_kernels_generic;
    s.n_threads  = 1;
    s.beam_width = 1;

    enum { NONE, EN, EN_RU, EN_HE_RU, EN_JA_RU, EN_EL, EN_PL_RU, N_SETS };
    const char * const languages[N_SETS][3] = {
        { NULL }, { "en" }, { "en-US", "ru_RU" }, { "en", "he", "ru" }, { "en", "ja", "ru" }, { "en", "el" },
        { "en", "pl", "ru" },
    };
    const int n_languages[N_SETS] = { 0, 1, 2, 3, 3, 2, 3 };
    const struct {
        const char * what;
        int          set, words, first, second;
        float        lead;  // how much likelier `first` is
        int          expected;
    } cases[] = {
        { "without languages nothing changes", NONE, 1, DVA, DVA_RU, 1.0f, DVA },
        { "a Russian word in a-z goes back to Cyrillic", EN_RU, 1, DVA, DVA_RU, 3.9f, DVA_RU },
        { "a word in a-z stays with a person who writes Polish", EN_PL_RU, 1, DVA, DVA_RU, 1.0f, DVA },
        { "a clearly English word stays", EN_RU, 1, DVA, DVA_RU, 4.1f, DVA },
        { "the leads of the words add up", EN_RU, 2, DVA, DVA_RU, 2.1f, DVA },
        { "without a Cyrillic keyboard a-z stays", EN, 1, DVA, DVA_RU, 1.0f, DVA },
        { "a keyboard this model has no letters for is no objection", EN_HE_RU, 1, DVA, DVA_RU, 3.0f, DVA_RU },
        { "a language we know nothing about turns it off", EN_JA_RU, 1, DVA, DVA_RU, 1.0f, DVA },
        { "Greek has its own alphabet too", EN_EL, 1, DVA, DVA_EL, 3.0f, DVA_EL },
        { "a digit is not the person's alphabet", EN_RU, 1, DVA, THREE, 1.0f, DVA },
        { "a word that no language spells so gives way", EN_RU, 1, TIY_NO, TOY, 1.9f, TOY },
        { "but not to a much weaker one", EN_RU, 1, TIY_NO, TOY, 2.1f, TIY_NO },
        { "a Ukrainian word stays without a Ukrainian keyboard", EN_RU, 1, TIY_UK, TOY, 0.1f, TIY_UK },
        { "Russian stays for somebody with an English keyboard only", EN, 1, TOY, DVA, 1.0f, TOY },
        { "a Czech word stays among the languages in a-z", EN_RU, 1, PET_CS, PET, 0.1f, PET_CS },
        { "a Czech word gives way to a Russian one", EN_RU, 1, PET_CS, TOY, 3.9f, TOY },
        { "four words are few", EN_RU, 4, DVA, DVA_RU, 0.9f, DVA_RU },
        { "five words say their language themselves", EN_RU, 5, DVA, DVA_RU, 0.1f, DVA },
    };
    float proj[8 * JH];
    for (size_t c = 0; c < sizeof(cases) / sizeof(cases[0]); ++c) {
        memset(proj, 0, sizeof proj);
        for (int t = 0; t < cases[c].words; ++t) {
            for (int i = 0; i < NT; ++i) proj[t * JH + i] = -30.0f;
            proj[t * JH + cases[c].first]  = 9.0f;
            proj[t * JH + cases[c].second] = 9.0f - cases[c].lead;
            proj[t * JH + NT + 1]          = 10.0f;
        }
        CHECK(ore_session_set_languages(&s, languages[cases[c].set], n_languages[cases[c].set]) == ORE_OK,
              "languages: %s: not set", cases[c].what);
        s.dec.ext_enc_proj = proj;
        CHECK(ore_decode(&s, NULL, cases[c].words, ORE_SCAN_NONE), "languages: %s: failed", cases[c].what);
        int as_expected = s.dec.n_raw == cases[c].words;
        for (int i = 0; as_expected && i < s.dec.n_raw; ++i) {
            as_expected = s.dec.raw[i].id == cases[c].expected && s.dec.raw[i].step == i;
        }
        CHECK(as_expected, "languages: %s: got %d words, first %s", cases[c].what, s.dec.n_raw,
              s.dec.n_raw > 0 ? pieces[s.dec.raw[0].id] : "none");
    }

    // An English word inside a Russian phrase is what the person said.
    memset(proj, 0, sizeof proj);
    for (int t = 0; t < 2; ++t) {
        for (int i = 0; i < NT; ++i) proj[t * JH + i] = -30.0f;
        proj[t * JH + (t ? DVA : TOY)] = 9.0f;
        proj[t * JH + DVA_RU]          = 8.0f;
        proj[t * JH + NT + 1]          = 10.0f;
    }
    CHECK(ore_session_set_languages(&s, languages[EN_RU], 2) == ORE_OK, "languages: not set");
    CHECK(ore_decode(&s, NULL, 2, ORE_SCAN_NONE) && s.dec.n_raw == 2 && s.dec.raw[0].id == TOY &&
              s.dec.raw[1].id == DVA, "languages: a mixed phrase stays mixed");

    // A word the person taught stays as they wrote it, though the plain reading
    // is Russian and nearly as likely.
    const char * taught[] = { "C" };
    CHECK(ore_session_set_vocabulary(&s, taught, 1) == ORE_OK, "languages: vocabulary not set");
    for (int i = 0; i < NT; ++i) proj[i] = -30.0f;
    proj[DVA_RU] = 9.0f;
    proj[C]      = 8.0f;
    CHECK(ore_decode(&s, NULL, 1, ORE_SCAN_NONE) && s.dec.n_raw == 1 && s.dec.raw[0].id == C,
          "languages: a taught word was taken away");
    CHECK(ore_session_set_vocabulary(&s, NULL, 0) == ORE_OK, "languages: vocabulary not cleared");

    // Nor is one that the person's dictionary looks for as it came out.
    const ore_taught_form misheard = { "Dva", 1 };
    memset(proj, 0, sizeof proj);
    for (int i = 0; i < NT; ++i) proj[i] = -30.0f;
    proj[DVA]    = 9.0f;
    proj[DVA_RU] = 8.0f;
    proj[NT + 1] = 10.0f;
    CHECK(ore_decode(&s, NULL, 1, ORE_SCAN_NONE) && s.dec.n_raw == 1 && s.dec.raw[0].id == DVA_RU,
          "languages: a word that nobody taught stayed in a-z");
    CHECK(ore_session_set_taught(&s, &misheard, 1) == ORE_OK, "languages: a taught form not set");
    CHECK(ore_decode(&s, NULL, 1, ORE_SCAN_NONE) && s.dec.n_raw == 1 && s.dec.raw[0].id == DVA,
          "languages: a taught form went to another alphabet");
    CHECK(ore_session_set_taught(&s, NULL, 0) == ORE_OK, "languages: a taught form not cleared");

    CHECK(ore_session_set_languages(NULL, NULL, 0) == ORE_ERR_INVALID, "languages: a session is needed");
    CHECK(ore_session_set_languages(&s, NULL, 1) == ORE_ERR_INVALID, "languages: a list is needed");
    CHECK(ore_session_set_languages(&s, NULL, 0) == ORE_OK && s.letters == NULL, "languages: not cleared");

    // The vocabulary also built a piece map and scratch for span scoring.
    ore_session_trim(&s);
    free(s.dec.raw);
    free(zero);
    free(eye);
}

static void test_beam_and_trie_fixes(void) {
    // Synthetic TDT model matching test_boost_beam_and_span_score, with an
    // active 1-layer LSTM predictor so downstream context can overturn an
    // earlier runner-up hypothesis when the beam stays alive.
    enum { H = 4, L = 1, JH = 16, NT = 7, ND = 5 };
    const char * pieces[NT] = {
        "\xE2\x96\x81Q", "w", "en", "\xE2\x96\x81Qu", "\xE2\x96\x81""apple", "\xE2\x96\x81""bad", "<blank>"
    };
    uint32_t plen[NT];
    uint8_t  ptype[NT];
    for (int i = 0; i < NT; ++i) {
        plen[i]  = (uint32_t) strlen(pieces[i]);
        ptype[i] = (i == NT - 1) ? 3 : 1;
    }

    struct ore_model m;
    memset(&m, 0, sizeof m);
    m.pred_hidden     = H;
    m.pred_layers     = L;
    m.joint_hidden    = JH;
    m.n_token_cls     = NT;
    m.blank_id        = NT - 1;
    m.n_dur           = ND;
    m.joint_n         = NT + ND;
    m.max_symbols     = 10;
    m.mel.sample_rate = 16000;
    m.mel.hop_length  = 160;
    m.vocab.n_tokens  = NT;
    m.vocab.piece     = pieces;
    m.vocab.piece_len = plen;
    m.vocab.type      = ptype;
    m.vocab.unk_id    = -1;
    for (int i = 0; i < ND; ++i) m.durations[i] = i;

    float * embed  = (float *) calloc((size_t) NT * H, sizeof(float));
    float * wx     = (float *) calloc((size_t) 4 * H * H, sizeof(float));
    float * wh     = (float *) calloc((size_t) 4 * H * H, sizeof(float));
    float * lb     = (float *) calloc((size_t) 4 * H, sizeof(float));
    float * pw     = (float *) calloc((size_t) JH * H, sizeof(float));
    float * pb     = (float *) calloc((size_t) JH, sizeof(float));
    float * eye_ow = (float *) calloc((size_t) JH * JH, sizeof(float));
    float * ob     = (float *) calloc((size_t) JH, sizeof(float));
    for (int i = 0; i < JH; ++i) eye_ow[i * JH + i] = 1.0f;

    m.embed.f32      = embed;
    m.lstm_wx[0].f32 = wx;
    m.lstm_wh[0].f32 = wh;
    m.lstm_b         = lb;
    m.pred_w.f32     = pw;
    m.pred_b         = pb;
    m.out_w.f32      = eye_ow;
    m.out_b          = ob;

    struct ore_session s;
    memset(&s, 0, sizeof s);
    s.m          = &m;
    s.k          = &ore_kernels_generic;
    s.n_threads  = 1;
    s.beam_width = 4;

    // --- Bug #1: Pruning margin must stay in total log-prob units past 20 tokens ---
    // Configure LSTM unit 0 to stay positive (+0.76) after token 0 or token 1 and
    // negative (-0.76) after token 3, strongly sharpening token 1's log-softmax
    // over three ambiguous frames (21..23) to overcome a full 2.0-nat lag at frame 20.
    embed[0 * H + 0]        = 4.0f;
    embed[1 * H + 0]        = 4.0f;
    embed[3 * H + 0]        = -4.0f;
    wx[(2 * H + 0) * H + 0] = 1.0f;  // g gate reads embed[tok][0]
    lb[0]                   = 6.0f;  // i gate ~ 1
    lb[H + 0]               = -6.0f; // f gate ~ 0 (fresh per token)
    lb[3 * H + 0]           = 6.0f;  // o gate ~ 1
    pw[1 * H + 0]           = 8.0f;  // pred_p[1] ~ +6.08 after tok 0/1, -6.08 after tok 3
    {
        float proj25[25 * JH];
        memset(proj25, 0, sizeof proj25);
        for (int t = 0; t < 20; ++t) {
            proj25[t * JH + 4]      = 10.0f;  // 20x "▁apple"
            proj25[t * JH + 6]      = 1.0f;
            proj25[t * JH + NT + 1] = 10.0f;
        }
        // Frame 20: tok 3 leads tok 0 by 2.0 nats (well within prune_margin=6.5,
        // but 6.5 / 22 = 0.295 kills tok 0 when prune_margin is wrongly divided).
        proj25[20 * JH + 3]      = 9.0f;
        proj25[20 * JH + 0]      = 7.0f;
        proj25[20 * JH + 6]      = 1.0f;
        proj25[20 * JH + NT + 1] = 10.0f;
        // Frames 21..23: 3-way tie (tok 2, tok 5, blank -> only 2 non-blank + 1 blank
        // expansions from tok 3, leaving beam slot 4 open for [...,0,1]!) paying
        // ~-1.10 nats/frame = -3.30 total after tok 3, while pred_p[1] pushes tok 1
        // to ~12.08 (-0.01/frame) after tok 0->1, overcoming the 2.0-nat lag cleanly.
        for (int t = 21; t <= 23; ++t) {
            proj25[t * JH + 1]      = 6.0f;
            proj25[t * JH + 2]      = 6.0f;
            proj25[t * JH + 5]      = 6.01f;
            proj25[t * JH + 6]      = 5.9f;
            proj25[t * JH + NT + 1] = 10.0f;
        }
        proj25[24 * JH + 6]      = 10.0f;
        proj25[24 * JH + NT + 1] = 10.0f;

        s.dec.ext_enc_proj = proj25;
        CHECK(ore_decode(&s, NULL, 25, ORE_SCAN_NONE), "beam_bug1: decode failed");
        CHECK(s.dec.n_raw == 24 && s.dec.raw[20].id == 0 && s.dec.raw[21].id == 1 && s.dec.raw[23].id == 1,
              "beam_bug1: beam collapsed at n_toks=20 (2.0-nat lag); expected [...,0,1,1,1], got n=%d [...,%d,%d,%d]",
              s.dec.n_raw,
              s.dec.n_raw > 20 ? s.dec.raw[20].id : -1,
              s.dec.n_raw > 21 ? s.dec.raw[21].id : -1,
              s.dec.n_raw > 23 ? s.dec.raw[23].id : -1);
    }

    // Reset predictor weights to zero for Bugs #2-#4.
    memset(embed, 0, sizeof(float) * (size_t) NT * H);
    memset(wx, 0, sizeof(float) * (size_t) 4 * H * H);
    memset(lb, 0, sizeof(float) * (size_t) 4 * H);
    memset(pw, 0, sizeof(float) * (size_t) JH * H);

    // --- Bug #2: Forced dur=1 losing blank must score dur=1 log-prob, not argmax dur=4 ---
    {
        float proj3[3 * JH];
        memset(proj3, 0, sizeof proj3);
        // Frame 0: tok 0 slightly beats blank (blank_won=0); dur=4 is argmax (12.0),
        // dur=1 is strongly disfavored (2.0 -> logp(dur=1) ~ -10.0).
        proj3[0 * JH + 0]      = 8.1f;
        proj3[0 * JH + 6]      = 8.0f;
        proj3[0 * JH + NT + 4] = 12.0f;
        proj3[0 * JH + NT + 1] = 2.0f;
        // Frames 1..2 emit two high-confidence tokens so a losing blank that
        // wrongly steals dur=4's log-prob (0.0) beats [tok 0] via +0.70 length reward.
        proj3[1 * JH + 1]      = 10.0f;
        proj3[1 * JH + 6]      = 1.0f;
        proj3[1 * JH + NT + 1] = 10.0f;
        proj3[2 * JH + 2]      = 10.0f;
        proj3[2 * JH + 6]      = 1.0f;
        proj3[2 * JH + NT + 1] = 10.0f;

        s.dec.ext_enc_proj = proj3;
        ore_session_set_token_reward(&s, 0.35f);
        CHECK(ore_decode(&s, NULL, 3, ORE_SCAN_NONE), "beam_bug2: decode failed");
        ore_session_set_token_reward(&s, 0.0f);
        CHECK(s.dec.n_raw == 1 && s.dec.raw[0].id == 0,
              "beam_bug2: forced dur=1 blank stole argmax dur=4 score; expected [0], got n=%d [%d,%d]",
              s.dec.n_raw,
              s.dec.n_raw > 0 ? s.dec.raw[0].id : -1,
              s.dec.n_raw > 1 ? s.dec.raw[1].id : -1);
    }

    // --- Bug #3: Personal Dictionary trie-boosted token must not be pre-pruned before boost ---
    {
        const char * vocab[] = { "Qwen" };
        CHECK(ore_session_set_vocabulary(&s, vocab, 1) == ORE_OK, "beam_bug3: set vocab failed");
        float proj8[8 * JH];
        memset(proj8, 0, sizeof proj8);
        // Frame 0 (dur=2): "▁Q" wins cleanly, entering trie state "▁Q".
        proj8[0 * JH + 0]      = 10.0f;
        proj8[0 * JH + 6]      = 1.0f;
        proj8[0 * JH + NT + 2] = 10.0f;
        proj8[1 * JH + 6]      = 10.0f;
        proj8[1 * JH + NT + 1] = 10.0f;
        // Frame 2 (dur=2): "▁bad" is 10.0 (raw_floor=4.5), while "w" is 4.2
        // (5.8 below best_raw, pruned if raw_floor is checked BEFORE trie boost!).
        proj8[2 * JH + 5]      = 10.0f;
        proj8[2 * JH + 1]      = 4.2f;
        proj8[2 * JH + 6]      = 1.0f;
        proj8[2 * JH + NT + 2] = 10.0f;
        proj8[3 * JH + 6]      = 10.0f;
        proj8[3 * JH + NT + 1] = 10.0f;
        // Frame 4 (dur=2): "en" wins cleanly, completing "Qwen" (total gap ~-5.8 over 6 frames).
        proj8[4 * JH + 2]      = 10.0f;
        proj8[4 * JH + 6]      = 1.0f;
        proj8[4 * JH + NT + 2] = 10.0f;
        proj8[5 * JH + 6]      = 10.0f;
        proj8[5 * JH + NT + 1] = 10.0f;
        proj8[6 * JH + 6]      = 10.0f;
        proj8[6 * JH + NT + 1] = 10.0f;
        proj8[7 * JH + 6]      = 10.0f;
        proj8[7 * JH + NT + 1] = 10.0f;

        s.dec.ext_enc_proj = proj8;
        CHECK(ore_decode(&s, NULL, 8, ORE_SCAN_NONE), "beam_bug3: decode failed");
        CHECK(s.dec.n_raw == 3 && s.dec.raw[0].id == 0 && s.dec.raw[1].id == 1 && s.dec.raw[2].id == 2,
              "beam_bug3: trie-boosted 'w' was pre-pruned; expected [0,1,2], got n=%d [%d,%d,%d]",
              s.dec.n_raw,
              s.dec.n_raw > 0 ? s.dec.raw[0].id : -1,
              s.dec.n_raw > 1 ? s.dec.raw[1].id : -1,
              s.dec.n_raw > 2 ? s.dec.raw[2].id : -1);

        // --- Bug #4a: Beam mode must verify boosted overrides and revert abandoned prefixes ---
        float proj3[3 * JH];
        memset(proj3, 0, sizeof proj3);
        proj3[0 * JH + 3]      = 9.0f;  // "▁Qu"
        proj3[0 * JH + 0]      = 7.5f;  // "▁Q" (boosted, then abandoned)
        proj3[0 * JH + 6]      = 1.0f;
        proj3[0 * JH + NT + 1] = 10.0f;
        proj3[1 * JH + 4]      = 10.0f; // "▁apple" abandons "Qwen"
        proj3[1 * JH + 6]      = 1.0f;
        proj3[1 * JH + NT + 1] = 10.0f;
        proj3[2 * JH + 6]      = 10.0f;
        proj3[2 * JH + NT + 1] = 10.0f;
        s.dec.ext_enc_proj     = proj3;
        CHECK(ore_decode(&s, NULL, 3, ORE_SCAN_NONE), "beam_bug4a: abandoned prefix decode failed");
        CHECK(s.dec.n_raw == 2 && s.dec.raw[0].id == 3 && s.dec.raw[1].id == 4,
              "beam_bug4a: beam did not revert abandoned boost prefix; expected [3,4], got n=%d [%d,%d]",
              s.dec.n_raw,
              s.dec.n_raw > 0 ? s.dec.raw[0].id : -1,
              s.dec.n_raw > 1 ? s.dec.raw[1].id : -1);

        // Strongly mismatched completed boost must also be rejected in beam mode.
        memset(proj8, 0, sizeof proj8);
        proj8[0 * JH + 3] = 9.5f; proj8[0 * JH + 0] = 7.0f; proj8[0 * JH + 6] = 1.0f; proj8[0 * JH + NT + 2] = 10.0f;
        proj8[1 * JH + 6] = 10.0f; proj8[1 * JH + NT + 1] = 10.0f;
        proj8[2 * JH + 2] = 9.5f; proj8[2 * JH + 1] = 6.0f; proj8[2 * JH + 6] = 1.0f; proj8[2 * JH + NT + 2] = 10.0f;
        proj8[3 * JH + 6] = 10.0f; proj8[3 * JH + NT + 1] = 10.0f;
        proj8[4 * JH + 1] = 9.5f; proj8[4 * JH + 2] = 6.0f; proj8[4 * JH + 6] = 1.0f; proj8[4 * JH + NT + 2] = 10.0f;
        proj8[5 * JH + 6] = 10.0f; proj8[5 * JH + NT + 1] = 10.0f;
        proj8[6 * JH + 6] = 10.0f; proj8[6 * JH + NT + 1] = 10.0f;
        proj8[7 * JH + 6] = 10.0f; proj8[7 * JH + NT + 1] = 10.0f;
        s.dec.ext_enc_proj = proj8;
        CHECK(ore_decode(&s, NULL, 8, ORE_SCAN_NONE), "beam_bug4a: mismatched override decode failed");
        CHECK(s.dec.n_raw >= 1 && s.dec.raw[0].id == 3,
              "beam_bug4a: beam failed to reject mismatched override; expected first=3, got n=%d first=%d",
              s.dec.n_raw, s.dec.n_raw > 0 ? s.dec.raw[0].id : -1);

        CHECK(ore_session_set_vocabulary(&s, NULL, 0) == ORE_OK, "beam_bug4: clear vocab failed");
    }

    // --- Bug #4b: Beam mode must honor ORE_SCAN_FRAGMENT single-step blank rescan ---
    {
        float proj4[4 * JH];
        memset(proj4, 0, sizeof proj4);
        // Frame 0: strong blank with dur=4 jumps past the entire 4-frame fragment.
        proj4[0 * JH + 6]      = 12.0f;
        proj4[0 * JH + NT + 4] = 12.0f;
        // Frame 1: clear word "▁apple" skipped by the dur=4 jump on pass 1.
        proj4[1 * JH + 4]      = 10.0f;
        proj4[1 * JH + 6]      = 1.0f;
        proj4[1 * JH + NT + 1] = 10.0f;
        proj4[2 * JH + 6]      = 10.0f;
        proj4[2 * JH + NT + 1] = 10.0f;
        proj4[3 * JH + 6]      = 10.0f;
        proj4[3 * JH + NT + 1] = 10.0f;

        s.dec.ext_enc_proj = proj4;
        CHECK(ore_decode(&s, NULL, 4, ORE_SCAN_FRAGMENT), "beam_bug4b: fragment rescan failed");
        CHECK(s.dec.n_raw == 1 && s.dec.raw[0].id == 4,
              "beam_bug4b: beam skipped ORE_SCAN_FRAGMENT rescan; expected [4], got n=%d",
              s.dec.n_raw);
    }

    // --- Bug #4c: Beam onset rescue & session blank_bias work in beam and greedy ---
    {
        float proj4[4 * JH];
        memset(proj4, 0, sizeof proj4);
        // Frame 0: blank slightly above tok 0 (9.0 vs 8.2); frames 1..2: tok 1, tok 2.
        proj4[0 * JH + 0]      = 8.2f;
        proj4[0 * JH + 6]      = 9.0f;
        proj4[0 * JH + NT + 1] = 10.0f;
        proj4[1 * JH + 1]      = 10.0f;
        proj4[1 * JH + 6]      = 1.0f;
        proj4[1 * JH + NT + 1] = 10.0f;
        proj4[2 * JH + 2]      = 10.0f;
        proj4[2 * JH + 6]      = 1.0f;
        proj4[2 * JH + NT + 1] = 10.0f;
        proj4[3 * JH + 6]      = 10.0f;
        proj4[3 * JH + NT + 1] = 10.0f;

        s.dec.ext_enc_proj = proj4;
        s.beam_width       = 4;
        ore_session_set_blank_bias(&s, 0.0f);
        CHECK(ore_decode(&s, NULL, 4, ORE_SCAN_NONE), "beam_bug4c: plain beam failed");
        CHECK(s.dec.n_raw == 2 && s.dec.raw[0].id == 1, "beam_bug4c: expected plain beam [1,2], got n=%d", s.dec.n_raw);

        CHECK(ore_decode_onset_rescue(&s, NULL, 4, 1.2f, 1), "beam_bug4c: beam onset rescue failed");
        CHECK(s.dec.n_raw == 3 && s.dec.raw[0].id == 0 && s.dec.raw[1].id == 1 && s.dec.raw[2].id == 2,
              "beam_bug4c: beam onset rescue expected [0,1,2], got n=%d first=%d",
              s.dec.n_raw, s.dec.n_raw > 0 ? s.dec.raw[0].id : -1);

        // Session blank_bias rescues frame 0 in both greedy and beam modes and resets cleanly.
        ore_session_set_blank_bias(&s, 1.2f);
        s.beam_width = 1;
        CHECK(ore_decode(&s, NULL, 4, ORE_SCAN_NONE), "beam_bug4c: greedy blank_bias failed");
        CHECK(s.dec.n_raw == 3 && s.dec.raw[0].id == 0, "beam_bug4c: greedy blank_bias expected [0,1,2], got n=%d", s.dec.n_raw);
        s.beam_width = 4;
        CHECK(ore_decode(&s, NULL, 4, ORE_SCAN_NONE), "beam_bug4c: beam blank_bias failed");
        CHECK(s.dec.n_raw == 3 && s.dec.raw[0].id == 0, "beam_bug4c: beam blank_bias expected [0,1,2], got n=%d", s.dec.n_raw);
        ore_session_set_blank_bias(&s, 0.0f);
    }

    ore_boost_free(s.dec.boost);
    free(s.dec.pm_slot);
    ore_qact_free(&s.dec.span_qact);
    ore_span_free(&s.dec);
    ore_buf * dbuf[] = { &s.dec.enc_proj, &s.dec.pred_proj, &s.dec.state,       &s.dec.logits,     &s.dec.probs,
                         &s.dec.boosted,  &s.dec.gates,     &s.dec.recur,       &s.dec.act,        &s.dec.x,
                         &s.dec.span_act, &s.dec.span_log,  &s.dec.span_pre_hc, &s.dec.span_pre_p0 };
    for (size_t i = 0; i < sizeof(dbuf) / sizeof(dbuf[0]); ++i) ore_free(dbuf[i]->p);
    free(s.dec.raw);
    free(embed);
    free(wx);
    free(wh);
    free(lb);
    free(pw);
    free(pb);
    free(eye_ow);
    free(ob);
}

static int always_abort_cb(void * user) {
    int * count = (int *) user;
    if (count) ++(*count);
    return 1;
}

// Words without marks: thirteen or so at four frames each, on a joint network
// that passes its input through, so a frame's values are the tokens' scores.
enum { MK_BLANK = 24, MK_NT = 25, MK_ND = 5, MK_J = MK_NT + MK_ND, MK_STEP = 4, MK_MAX = 20 };

typedef struct {
    struct ore_model   m;
    struct ore_session s;
    float              frames[MK_MAX * MK_STEP][MK_J];
    int                n;
    uint32_t           lens[MK_NT];
    uint8_t            types[MK_NT];
} marks_case;

static void marks_say(marks_case * c, const int * ids, int n) {
    ore_dec * d = &c->s.dec;
    free(d->raw);
    d->raw   = (ore_raw_token *) calloc((size_t) n, sizeof(ore_raw_token));
    d->n_raw = d->cap_raw = n;
    c->n     = n;
    memset(c->frames, 0, sizeof c->frames);
    for (int t = 0; t < n * MK_STEP; ++t) {
        const int spoken = t % MK_STEP == 0;
        c->frames[t][spoken ? ids[t / MK_STEP] : MK_BLANK] = 10.0f;
        c->frames[t][MK_NT + 1]                             = 1.0f;  // one frame on
    }
    for (int i = 0; i < n; ++i) d->raw[i] = (ore_raw_token) { .id = ids[i], .p = 0.9f, .step = i * MK_STEP, .duration = 2 };
    d->last_proj = &c->frames[0][0];
    d->last_T    = n * MK_STEP;
}

// The score of a token in the pause after word `i`, where blank has 10.
static void marks_near(marks_case * c, int i, int id, float score) { c->frames[i * MK_STEP + 2][id] = score; }

static const char * marks_text(marks_case * c) {
    static char text[512];
    size_t      n = 0;
    for (int i = 0; i < c->s.dec.n_raw; ++i) n += ore_raw_text(&c->m, c->s.dec.raw, c->s.dec.n_raw, i, text + n);
    text[n] = 0;
    return text;
}

#define MARKS_ARE(want, what) \
    CHECK(strcmp(marks_text(&c), want) == 0, "marks: %s: \"%s\"", what, marks_text(&c))

// A network whose tokens are `pieces`, the last one blank.
static void marks_model(marks_case * c, const char ** pieces, int unk) {
    enum { H = 4 };
    static float zeros[MK_J * MK_J], eye[MK_J * MK_J];
    memset(c, 0, sizeof *c);
    for (int i = 0; i < MK_NT; ++i) {
        c->lens[i]  = (uint32_t) strlen(pieces[i]);
        c->types[i] = i == MK_BLANK ? 3 : i == unk ? 2 : 1;
    }
    for (int i = 0; i < MK_J; ++i) eye[i * MK_J + i] = 1.0f;
    c->m.pred_hidden = H;
    c->m.pred_layers = 1;
    c->m.joint_hidden = c->m.joint_n = MK_J;
    c->m.n_token_cls = c->m.vocab.n_tokens = MK_NT;
    c->m.blank_id        = MK_BLANK;
    c->m.n_dur           = MK_ND;
    c->m.max_symbols     = 10;
    c->m.vocab.piece     = pieces;
    c->m.vocab.piece_len = c->lens;
    c->m.vocab.type      = c->types;
    c->m.vocab.unk_id    = -1;
    for (int i = 0; i < MK_ND; ++i) c->m.durations[i] = i;
    c->m.embed.f32 = c->m.lstm_wx[0].f32 = c->m.lstm_wh[0].f32 = c->m.pred_w.f32 = zeros;
    c->m.lstm_b = c->m.pred_b = c->m.out_b = zeros;
    c->m.out_w.f32 = eye;
    c->s.m         = &c->m;
    c->s.k         = &ore_kernels_generic;
    c->s.n_threads = c->s.beam_width = 1;
}

static void marks_free(marks_case * c) {
    ore_dec * d      = &c->s.dec;
    ore_buf * bufs[] = { &d->pred_proj, &d->state, &d->logits, &d->probs, &d->boosted, &d->gates, &d->recur, &d->act, &d->x };
    for (size_t i = 0; i < sizeof(bufs) / sizeof(bufs[0]); ++i) ore_free(bufs[i]->p);
    ore_boost_free(d->boost);
    ore_taught_free(c->s.taught);
    free(d->raw);
    free(d->pm_slot);
}

// Hands over the forms of a person's dictionary, all with their endings or all without.
static void teach(marks_case * c, const char * const * forms, int n, int endings) {
    ore_taught_form list[8];
    for (int i = 0; i < n; ++i) list[i] = (ore_taught_form) { forms[i], endings };
    CHECK(ore_session_set_taught(&c->s, list, n) == ORE_OK, "taught: not set");
}

static void test_marks(void) {
    enum { COMMA, STOP, ASK, I_, BIG_I, THINK, THE, AND, OF, BIG_O, F, KIT, BIG_KIT, IS, X, DAS, IST, M, K_, KI_, UNK, T_, DON, LONG };
    static const char * pieces[MK_NT] = {
        ",",  ".",  "?",      "\xE2\x96\x81i",   "\xE2\x96\x81I",   "\xE2\x96\x81think", "\xE2\x96\x81the",
        "\xE2\x96\x81" "and", "\xE2\x96\x81of",  "\xE2\x96\x81O",   "f",                 "\xE2\x96\x81kit",
        "\xE2\x96\x81Kit",    "\xE2\x96\x81is",  "\xE2\x96\x81x",   "\xE2\x96\x81" "das", "\xE2\x96\x81ist",
        "'m",                 "\xE2\x96\x81k",   "\xE2\x96\x81ki",  "<unk>",             "t",
        "\xE2\x96\x81" "don", "abcdefghijabcdefghijabcdefghijabcdefghij", "<blank>",
    };
    static marks_case c;
    marks_model(&c, pieces, UNK);

    // A comma three nats behind silence, a full stop one and a half behind.
    const int bare[13] = { AND, I_, THINK, THE, KIT, IS, OF, THE, KIT, AND, THE, KIT, IS };
    marks_say(&c, bare, 13);
    marks_near(&c, 2, COMMA, 7.0f);
    marks_near(&c, 5, STOP, 8.5f);
    marks_near(&c, 5, COMMA, 6.0f);
    marks_near(&c, 9, COMMA, 5.0f);  // too far behind
    marks_near(&c, 12, ASK, 9.0f);
    marks_near(&c, 12, COMMA, 9.0f);
    ore_restore_marks(&c.s, 0);
    MARKS_ARE(" and I think, the kit is. Of the kit and the kit is?", "a comma, a full stop, a question mark");
    for (int i = 0, w = 0; i < c.s.dec.n_raw; ++i) {
        const ore_raw_token t = c.s.dec.raw[i];
        if (ore_piece_starts_word(&c.m, t.id)) ++w;
        const int last = i + 1 == c.s.dec.n_raw || ore_piece_starts_word(&c.m, c.s.dec.raw[i + 1].id);
        if (ore_piece_starts_word(&c.m, t.id)) CHECK(t.step == (w - 1) * MK_STEP, "marks: word %d moved", w);
        if (last) CHECK(t.step + t.duration == (w - 1) * MK_STEP + 2, "marks: word %d changed its length", w);
    }
    // What has its marks stays as it is, and so does what the second look made.
    const int before = c.s.dec.n_raw;
    ore_restore_marks(&c.s, 0);
    CHECK(c.s.dec.n_raw == before, "marks: a second pass changed the text");

    // The model may ask for a large letter; the first word gets one only where
    // a sentence can begin, a taught word never.
    marks_say(&c, bare, 13);
    c.frames[4 * MK_STEP][BIG_KIT] = 11.0f;
    c.frames[8 * MK_STEP][BIG_KIT] = 9.0f;
    ore_restore_marks(&c.s, 1);
    MARKS_ARE(" and I think the Kit is of the kit and the kit is", "a name");
    const char * taught[] = { "kit" };
    CHECK(ore_session_set_vocabulary(&c.s, taught, 1) == ORE_OK, "marks: set vocabulary failed");
    marks_say(&c, bare, 13);
    c.frames[4 * MK_STEP][BIG_KIT] = 11.0f;
    ore_restore_marks(&c.s, 1);
    MARKS_ARE(" and I think the kit is of the kit and the kit is", "a taught word");
    CHECK(ore_session_set_vocabulary(&c.s, NULL, 0) == ORE_OK, "marks: clear vocabulary failed");

    // Letters of a name spelled out are no sentences.
    const int spelled[13] = { AND, I_, M, THE, X, X, OF, THE, KIT, AND, THE, KIT, IS };
    marks_say(&c, spelled, 13);
    marks_near(&c, 4, STOP, 9.5f);
    marks_near(&c, 5, STOP, 9.5f);
    ore_restore_marks(&c.s, 0);
    MARKS_ARE(" and I'm the x x of the kit and the kit is", "letters");

    // Only the end of the text that has no marks is read again.
    const int half[18] = { AND, I_, THINK, THE, KIT, STOP, OF, THE, KIT, AND, I_, THINK, THE, KIT, IS, OF, THE, KIT };
    marks_say(&c, half, 18);
    marks_near(&c, 2, COMMA, 9.0f);
    marks_near(&c, 8, COMMA, 9.0f);
    ore_restore_marks(&c.s, 1);
    MARKS_ARE(" and i think the kit. of the kit, and I think the kit is of the kit", "a bare end");

    // Five words are enough, in a whole take and after a mark.
    marks_say(&c, bare, 6);
    marks_near(&c, 5, STOP, 8.5f);
    marks_near(&c, 5, COMMA, 9.5f);
    ore_restore_marks(&c.s, 1);
    MARKS_ARE(" and I think the kit is.", "a short take");
    marks_say(&c, bare, 4);
    marks_near(&c, 3, STOP, 9.5f);
    ore_restore_marks(&c.s, 1);
    MARKS_ARE(" and i think the", "four words");
    marks_say(&c, bare, 1);
    marks_near(&c, 0, STOP, 9.5f);
    ore_restore_marks(&c.s, 1);
    MARKS_ARE(" and", "one word");
    marks_say(&c, half, 11);
    marks_near(&c, 10, STOP, 9.5f);
    ore_restore_marks(&c.s, 1);
    MARKS_ARE(" and i think the kit. of the kit and I.", "a short end after a mark");
    marks_say(&c, half, 10);
    marks_near(&c, 9, STOP, 9.5f);
    ore_restore_marks(&c.s, 1);
    MARKS_ARE(" and i think the kit. of the kit and", "four words after a mark");
    const int few[6] = { KIT, OF, KIT, OF, KIT, IS };
    marks_say(&c, few, 6);
    marks_near(&c, 5, STOP, 9.5f);
    ore_restore_marks(&c.s, 1);
    MARKS_ARE(" kit of kit of kit is", "one common word is too few");

    // "i" as the name of a thing keeps its size unless the model says otherwise.
    const int index[8] = { THE, I_, OF, THE, KIT, AND, I_, IS };
    marks_say(&c, index, 8);
    marks_near(&c, 6, STOP, 9.5f);
    ore_restore_marks(&c.s, 1);
    MARKS_ARE(" the i of the kit and i is", "a letter, not the speaker");

    // Letters the alphabet lacks count as written: "don't" is English, a "ς" is not,
    // and no mark comes between a word and its letter.
    const int unknown[8] = { I_, DON, UNK, T_, THINK, OF, KIT, UNK };
    marks_say(&c, unknown, 8);
    marks_near(&c, 1, STOP, 9.5f);
    marks_near(&c, 2, COMMA, 9.5f);
    marks_near(&c, 3, COMMA, 9.5f);
    marks_near(&c, 7, STOP, 9.5f);
    ore_restore_marks(&c.s, 1);
    MARKS_ARE(" I don't, think of kit.", "a letter the alphabet lacks");

    // A word longer than any in English: nothing is read past the buffer.
    const int longest[10] = { AND, I_, THINK, THE, KIT, LONG, LONG, LONG, LONG, IS };
    marks_say(&c, longest, 10);
    marks_near(&c, 9, STOP, 9.5f);
    ore_restore_marks(&c.s, 1);
    CHECK(c.s.dec.n_raw == 10, "marks: a text with an endless word was changed");
    c.s.dec.n_raw = 0;
    ore_restore_marks(&c.s, 1);
    CHECK(c.s.dec.n_raw == 0, "marks: an empty take was changed");

    // Untouched: text that ends in a mark, other languages, a vocabulary
    // without marks, a take whose frames are gone, and everything once it is
    // switched off.
    const int read[14] = { AND, I_, THINK, THE, KIT, IS, OF, THE, KIT, AND, THE, KIT, IS, STOP };
    marks_say(&c, read, 14);
    marks_near(&c, 2, COMMA, 9.0f);
    ore_restore_marks(&c.s, 1);
    MARKS_ARE(" and i think the kit is of the kit and the kit is.", "read text");
    const int german[13] = { DAS, IST, DAS, KIT, DAS, IST, DAS, KIT, DAS, IST, DAS, KIT, IST };
    marks_say(&c, german, 13);
    marks_near(&c, 2, COMMA, 9.0f);
    ore_restore_marks(&c.s, 1);
    MARKS_ARE(" das ist das kit das ist das kit das ist das kit ist", "another language");
    marks_say(&c, bare, 13);
    marks_near(&c, 2, COMMA, 9.0f);
    c.s.dec.last_proj = NULL;
    ore_restore_marks(&c.s, 1);
    MARKS_ARE(" and i think the kit is of the kit and the kit is", "no frames");
    marks_say(&c, bare, 13);
    marks_near(&c, 2, COMMA, 9.0f);
    ore_session_set_marks(&c.s, 0);
    ore_restore_marks(&c.s, 1);
    MARKS_ARE(" and i think the kit is of the kit and the kit is", "switched off");
    ore_session_set_marks(&c.s, 1);
    free(c.s.dec.pm_slot);
    c.s.dec.pm_slot = NULL;
    pieces[COMMA]   = "\xE2\x96\x81,";
    c.lens[COMMA]   = 4;
    ore_restore_marks(&c.s, 1);
    MARKS_ARE(" and i think the kit is of the kit and the kit is", "no comma to write");
    marks_free(&c);
}

// Russian goes the same way, with letters of two bytes.
static void test_marks_russian(void) {
    enum { COMMA, STOP, ASK, SHOW, ME, BILL, WHICH, I_, NOT, KNOW, YES, BIG_D, A, ANNA, WELL, DOES, AND, SMALL_I, KIT, DASH, YI };
    static const char * pieces[MK_NT] = {
        ",",      ".",      "?",     "\xE2\x96\x81" "покажи", "\xE2\x96\x81" "мне",  "\xE2\x96\x81" "платеж", "\xE2\x96\x81" "который", "\xE2\x96\x81" "я",
        "\xE2\x96\x81" "не",    "\xE2\x96\x81" "знаю",  "\xE2\x96\x81" "да",   "\xE2\x96\x81" "Д",      "а",     "\xE2\x96\x81" "Анна",   "\xE2\x96\x81" "добре",   "\xE2\x96\x81" "прави",
        "\xE2\x96\x81" "и",     "\xE2\x96\x81" "i",     "\xE2\x96\x81" "kit",  "\xE2\x96\x81" "—",      "\xE2\x96\x81" "їх",   "\xE2\x96\x81" "о",      "о",        "<unk>",
        "<blank>",
    };
    static marks_case c;
    marks_model(&c, pieces, 23);

    const int bare[10] = { SHOW, ME, BILL, WHICH, I_, NOT, KNOW, YES, I_, KNOW };
    marks_say(&c, bare, 10);
    marks_near(&c, 2, COMMA, 7.0f);
    marks_near(&c, 6, STOP, 8.5f);
    marks_near(&c, 9, STOP, 9.0f);
    ore_restore_marks(&c.s, 0);
    MARKS_ARE(" покажи мне платеж, который я не знаю. Да я знаю.", "Russian");
    const int before = c.s.dec.n_raw;
    ore_restore_marks(&c.s, 0);
    CHECK(c.s.dec.n_raw == before, "marks: a second pass changed the Russian text");
    // Somebody's dictionary looks for these two words with nothing between them.
    const char * phrase[] = { "Платёж который" };
    marks_say(&c, bare, 10);
    marks_near(&c, 1, COMMA, 7.0f);
    marks_near(&c, 2, COMMA, 7.0f);
    marks_near(&c, 6, STOP, 8.5f);
    teach(&c, phrase, 1, 1);
    ore_restore_marks(&c.s, 0);
    MARKS_ARE(" покажи мне, платеж который я не знаю. Да я знаю", "a taught phrase in Russian");
    CHECK(ore_session_set_taught(&c.s, NULL, 0) == ORE_OK, "marks: not cleared");

    // A name keeps its letter, a dash parts like a mark, and "i" is no pronoun.
    const int name[8] = { SHOW, ME, DASH, ANNA, I_, NOT, KNOW, SMALL_I };
    marks_say(&c, name, 8);
    marks_near(&c, 3, COMMA, 7.0f);
    marks_near(&c, 7, STOP, 9.0f);
    ore_restore_marks(&c.s, 1);
    MARKS_ARE(" покажи мне — Анна, я не знаю i.", "a name and a dash");

    // Bulgarian and Ukrainian share most letters, and stay as they are.
    const int bulgarian[7] = { WELL, YES, DOES, AND, YES, NOT, DOES };
    marks_say(&c, bulgarian, 7);
    marks_near(&c, 6, STOP, 9.5f);
    ore_restore_marks(&c.s, 1);
    MARKS_ARE(" добре да прави и да не прави", "Bulgarian");
    const int ukrainian[7] = { I_, NOT, KNOW, YI, ME, NOT, KNOW };
    marks_say(&c, ukrainian, 7);
    marks_near(&c, 6, STOP, 9.5f);
    ore_restore_marks(&c.s, 1);
    MARKS_ARE(" я не знаю їх мне не знаю", "Ukrainian");
    marks_free(&c);
}

// Numbers read out part by part: the pauses between the parts are no commas.
static void test_marks_numbers(void) {
    enum { COMMA, STOP, ASK, ME, NEED, CODE, HUNDREDS, TENS, FOUR, THIRD, FRIDAY, FIGURES, THE, IS, SIX, HUNDRED, SEVENTY, LAST, PLEASE };
#define SP "\xE2\x96\x81"
    static const char * pieces[MK_NT] = {
        ",",           ".",           "?",          SP "мне", SP "нужно", SP "код",  SP "шестьсот", SP "семьдесят",
        SP "четыре",   SP "третьего", SP "пятницей", SP "674", SP "the",   SP "is",   SP "six",      SP "hundred",
        SP "seventy",  SP "third",    SP "please",  SP "e1",  SP "e2",    SP "e3",   SP "e4",       "<unk>",
        "<blank>",
    };
#undef SP
    static marks_case c;
    marks_model(&c, pieces, 23);

    const int read_out[9] = { ME, NEED, HUNDREDS, TENS, FOUR, FOUR, CODE, ME, NEED };
    marks_say(&c, read_out, 9);
    for (int i = 0; i < 8; ++i) marks_near(&c, i, COMMA, 9.0f);
    marks_near(&c, 3, STOP, 9.8f);
    marks_near(&c, 8, STOP, 9.0f);
    ore_restore_marks(&c.s, 0);
    MARKS_ARE(" мне, нужно, шестьсот семьдесят четыре четыре, код, мне, нужно.", "a Russian number");

    // "Third" ends a number and does not begin one; Friday is no fifth.
    const int day[9] = { ME, NEED, TENS, THIRD, FOUR, FRIDAY, FIGURES, FOUR, CODE };
    marks_say(&c, day, 9);
    for (int i = 0; i < 8; ++i) marks_near(&c, i, COMMA, 9.0f);
    ore_restore_marks(&c.s, 0);
    MARKS_ARE(" мне, нужно, семьдесят третьего, четыре, пятницей, 674 четыре, код", "a day, a weekday and figures");

    const int english[9] = { THE, IS, PLEASE, SIX, HUNDRED, SEVENTY, LAST, SIX, PLEASE };
    marks_say(&c, english, 9);
    for (int i = 0; i < 8; ++i) marks_near(&c, i, COMMA, 9.0f);
    ore_restore_marks(&c.s, 0);
    MARKS_ARE(" the, is, please, six hundred seventy third, six, please", "an English number");
    marks_free(&c);
}

// A table of ore_session_set_spelling() for a few words, each in a bucket of its own.
enum { SPELL_HEAD = 8 + 4 * 16385, SPELL_MAX = 24 };
typedef struct {
    const char * word;
    int          often;  // sixths of a doubling, 128 more for a word with large letters
} typed_word;

static uint32_t typed_hash(const char * w) {
    uint64_t h = 0xCBF29CE484222325u;
    for (; *w; ++w) h = (h ^ (uint8_t) *w) * 0x100000001B3u;
    return (uint32_t) (h ^ (h >> 32));
}

static size_t spelling_table(uint8_t * out, const typed_word * words, int n) {
    uint32_t at = 0;
    memcpy(out, "ORS1", 4);
    for (uint32_t b = 0; b < 16384; ++b) {
        for (int i = 0; i < 4; ++i) out[8 + 4 * b + (uint32_t) i] = (uint8_t) (at >> (8 * i));
        for (int i = 0; i < n; ++i) {
            const uint32_t h = typed_hash(words[i].word);
            if (((h >> 16) & 16383) != b) continue;
            uint8_t * e = out + SPELL_HEAD + 3 * at++;
            e[0]        = (uint8_t) h;
            e[1]        = (uint8_t) (h >> 8);
            e[2]        = (uint8_t) words[i].often;
        }
    }
    for (int i = 0; i < 4; ++i) out[8 + 4 * 16384 + i] = out[4 + i] = (uint8_t) (at >> (8 * i));
    return SPELL_HEAD + 3 * (size_t) at;
}

// Lets the model write `ids`, with `other` in Latin letters `short_by` nats behind word `i`.
static void spelling_say(marks_case * c, const int * ids, int n, const int * other, const float * short_by) {
    marks_say(c, ids, n);
    for (int i = 0; i < n; ++i) {
        if (other[i] >= 0) c->frames[i * MK_STEP][other[i]] = 10.0f - short_by[i];
    }
    CHECK(ore_decode_leaning(&c->s, 0.0f) == 1, "spelling: the plain look failed");
}

static void test_usual_spelling(void) {
    enum {
        SHOW, DIGITAL_R, DIGITAL, BIG_DIGITAL, DEPLOY_R, DEPLOY, REAL_R, REAL, TIME_R, TIME, TUBE_R, TUBE, HOUSE_R, DOM,
        BIG_DIGITAL_R, YI, STILL, STOP, G_, GA_, GAB_R, GAB, A_R
    };
    static const char * pieces[MK_NT] = {
        "\xE2\x96\x81" "покажи", "\xE2\x96\x81" "диджитал", "\xE2\x96\x81" "digital", "\xE2\x96\x81" "Digital", "\xE2\x96\x81" "деплой",
        "\xE2\x96\x81" "deploy", "\xE2\x96\x81" "реал",     "\xE2\x96\x81" "real",    "\xE2\x96\x81" "тайм",    "\xE2\x96\x81" "time",
        "\xE2\x96\x81" "ютуб",   "\xE2\x96\x81" "YouTube",  "\xE2\x96\x81" "дом",     "\xE2\x96\x81" "dom",     "\xE2\x96\x81" "Диджитал",
        "\xE2\x96\x81" "їх",     "\xE2\x96\x81" "още",      ".",
        "\xE2\x96\x81" "г",      "\xE2\x96\x81" "га",       "\xE2\x96\x81" "габ",     "\xE2\x96\x81" "gab",     "а",
        "<unk>",                 "<blank>",
    };
    static const typed_word typed[] = { { "диджитал", 9 }, { "digital", 45 },      { "деплой", 40 }, { "deploy", 36 },
                                        { "реал", 38 },    { "real", 37 },         { "тайм", 40 },   { "time", 50 },
                                        { "ютуб", 44 },    { "youtube", 58 + 128 }, { "дом", 70 },    { "dom", 57 },
                                        { "gab", 20 },    { "реал-диджитал", 127 } };
    static uint8_t table[SPELL_HEAD + 3 * SPELL_MAX];
    const size_t   size = spelling_table(table, typed, (int) (sizeof(typed) / sizeof(typed[0])));
    uint8_t        scripts[MK_NT];
    for (int i = 0; i < MK_NT; ++i) {
        const char first = pieces[i][0] == '.' || pieces[i][0] == '<' ? 0 : pieces[i][strlen(pieces[i]) - 1];
        scripts[i]       = i == YI ? ORE_SCRIPT_OTHER_NON_LM : !first ? ORE_SCRIPT_NEUTRAL : first > 0 && first < 0x7F ? ORE_SCRIPT_LATIN_ASCII : ORE_SCRIPT_CYR_RU;
    }
    static marks_case c;
    marks_model(&c, pieces, 23);
    c.m.vocab.tok_script = scripts;

    CHECK(!ore_session_set_spelling(&c.s, table, size - 1), "spelling: took a table cut short");
    CHECK(!ore_session_set_spelling(&c.s, "ORS2", 4), "spelling: took something else for a table");
    table[8 + 4 * 700 + 3] = 1;
    CHECK(!ore_session_set_spelling(&c.s, table, size), "spelling: took a table that points outside");
    table[8 + 4 * 700 + 3] = 0;
    CHECK(ore_session_set_spelling(&c.s, table, size), "spelling: refused a good table");

    // "digital" is what people type, and "деплой" is.
    const int   take[5]  = { DEPLOY_R, SHOW, DIGITAL_R, SHOW, HOUSE_R };
    const int   latin[5] = { DEPLOY, -1, DIGITAL, -1, DOM };
    const float gap[5]  = { 3, 0, 3, 0, 3 };
    spelling_say(&c, take, 5, latin, gap);
    MARKS_ARE(" деплой покажи диджитал покажи дом", "the plain look");
    ore_usual_spelling(&c.s);
    MARKS_ARE(" деплой покажи digital покажи дом", "the usual spelling");
    CHECK(c.s.dec.raw[2].step == 2 * MK_STEP && c.s.dec.raw[3].step == 3 * MK_STEP, "spelling: a word moved");
    ore_usual_spelling(&c.s);
    MARKS_ARE(" деплой покажи digital покажи дом", "a second time");

    // How far behind the other letters may be.
    const float wide[5] = { 9, 0, 7, 0, 9 }, too_wide[5] = { 9, 0, 8.5f, 0, 9 };
    spelling_say(&c, take, 5, latin, wide);
    ore_usual_spelling(&c.s);
    MARKS_ARE(" деплой покажи digital покажи дом", "the firm look");
    spelling_say(&c, take, 5, latin, too_wide);
    ore_usual_spelling(&c.s);
    MARKS_ARE(" деплой покажи диджитал покажи дом", "a word that is surely Russian");

    // Half a word in each alphabet is what nobody types, however sure the model
    // is of the second half.
    const int   half[4] = { SHOW, DIGITAL, A_R, SHOW }, half_latin[4] = { -1, -1, -1, -1 };
    const float half_near[4] = { 0, 0, 0, 0 };
    spelling_say(&c, half, 4, half_latin, half_near);
    MARKS_ARE(" покажи digitalа покажи", "half and half");
    c.frames[2 * MK_STEP][STOP] = 9.0f;
    ore_usual_spelling(&c.s);
    MARKS_ARE(" покажи digital. покажи", "half and half, one alphabet");

    // A search with four guesses knows as well where Latin letters are near.
    spelling_say(&c, take, 5, latin, gap);
    c.s.beam_width       = 4;
    c.s.dec.ext_enc_proj = c.s.dec.last_proj;
    CHECK(ore_decode(&c.s, NULL, c.s.dec.last_T, ORE_SCAN_NONE) == 1, "spelling: four guesses failed");
    MARKS_ARE(" деплой покажи диджитал покажи дом", "four guesses");
    ore_usual_spelling(&c.s);
    MARKS_ARE(" деплой покажи digital покажи дом", "four guesses in the usual spelling");
    c.s.beam_width       = 1;
    c.s.dec.ext_enc_proj = NULL;

    // Two words are judged together: "реал" alone would stay.
    const int   two[3] = { SHOW, REAL_R, TIME_R }, two_latin[3] = { -1, REAL, TIME };
    const float two_near[3] = { 0, 2, 2 };
    spelling_say(&c, two, 3, two_latin, two_near);
    ore_usual_spelling(&c.s);
    MARKS_ARE(" покажи real time", "two words");
    const int alone_latin[3] = { -1, REAL, -1 };
    spelling_say(&c, two, 3, alone_latin, two_near);
    ore_usual_spelling(&c.s);
    MARKS_ARE(" покажи реал тайм", "one of the two");

    // A phrase that the app's own dictionary repairs has to reach it. Its words
    // by themselves are words like any other.
    const int   repaired[4] = { REAL_R, DIGITAL_R, SHOW, DIGITAL_R }, repaired_latin[4] = { -1, DIGITAL, -1, DIGITAL };
    const float repaired_near[4] = { 0, 2, 0, 2 };
    spelling_say(&c, repaired, 4, repaired_latin, repaired_near);
    ore_usual_spelling(&c.s);
    MARKS_ARE(" реал диджитал покажи digital", "a phrase for the dictionary");

    // Another word that is typed more often, but sounds different.
    const int other[5] = { -1, -1, TIME, -1, -1 };
    spelling_say(&c, take, 5, other, gap);
    ore_usual_spelling(&c.s);
    MARKS_ARE(" деплой покажи диджитал покажи дом", "another sound");

    // Large letters: a name keeps its own, other words take them from the Russian one.
    const int   sizes[4] = { BIG_DIGITAL_R, TUBE_R, DIGITAL_R, STOP }, sizes_latin[4] = { DIGITAL, TUBE, BIG_DIGITAL, -1 };
    const float sizes_near[4] = { 1, 1, 1, 0 };
    spelling_say(&c, sizes, 4, sizes_latin, sizes_near);
    ore_usual_spelling(&c.s);
    MARKS_ARE(" Digital YouTube digital.", "large letters");

    // The person's dictionary, other languages, no frames, no table: nothing changes.
    const int    own[3] = { SHOW, GAB_R, SHOW }, own_latin[3] = { -1, GAB, -1 };
    const float  own_near[3] = { 0, 3, 0 };
    const char * taught[]    = { "габ" };
    spelling_say(&c, own, 3, own_latin, own_near);
    ore_usual_spelling(&c.s);
    MARKS_ARE(" покажи gab покажи", "a word nobody types in Russian letters");
    spelling_say(&c, own, 3, own_latin, own_near);
    CHECK(ore_session_set_vocabulary(&c.s, taught, 1) == ORE_OK, "spelling: set vocabulary failed");
    ore_usual_spelling(&c.s);
    MARKS_ARE(" покажи габ покажи", "a taught word");
    CHECK(ore_session_set_vocabulary(&c.s, NULL, 0) == ORE_OK, "spelling: clear vocabulary failed");
    const int ukrainian[3] = { SHOW, DIGITAL_R, YI }, bulgarian[3] = { SHOW, DIGITAL_R, STILL }, third[3] = { -1, DIGITAL, -1 };
    spelling_say(&c, ukrainian, 3, third, own_near);
    ore_usual_spelling(&c.s);
    MARKS_ARE(" покажи диджитал їх", "Ukrainian");
    spelling_say(&c, bulgarian, 3, third, own_near);
    ore_usual_spelling(&c.s);
    MARKS_ARE(" покажи диджитал още", "Bulgarian");
    spelling_say(&c, take, 5, latin, gap);
    c.s.dec.last_proj = NULL;
    ore_usual_spelling(&c.s);
    MARKS_ARE(" деплой покажи диджитал покажи дом", "no frames");
    spelling_say(&c, take, 5, latin, gap);
    c.s.dec.other_from = 2;
    c.s.dec.other_to   = 3;
    ore_usual_spelling(&c.s);
    MARKS_ARE(" деплой покажи диджитал покажи дом", "a word from other frames");
    c.s.dec.other_from = c.s.dec.other_to = 0;
    CHECK(!ore_session_set_spelling(&c.s, NULL, 0), "spelling: NULL is no table");
    spelling_say(&c, take, 5, latin, gap);
    ore_usual_spelling(&c.s);
    MARKS_ARE(" деплой покажи диджитал покажи дом", "switched off");
    marks_free(&c);
}

// Somebody taught Ramble that its "клод" is their "Claude". Their dictionary comes after
// the engine and looks for "клод", so "cloud" would be the end of their word.
static void test_taught(void) {
    enum {
        END, SHOW, KLOD_R, CLOUD, BIG_KLOD, A_R, REAL_R, REAL, TIME_R, TIME, MERCH_R, MERCH, DEPLO_R, YA_R, DEPLOY, STOP,
        COMMA, DASH, CODE_R, CODE, YI_R, DIGITAL_R, DIGITAL
    };
#define SP "\xE2\x96\x81"
    static const char * pieces[MK_NT] = {
        "",         SP "покажи", SP "клод",  SP "cloud", SP "Клод",     "а",          SP "реал", SP "real", SP "тайм",
        SP "time",  SP "мерч",   SP "merch", SP "депло", "я",           SP "deploy",  ".",       ",",       "-",
        "код",      "code",      "й",        SP "диджитал", SP "digital", "<unk>",    "<blank>",
    };
#undef SP
    static const typed_word typed[] = { { "клод", 9 },  { "cloud", 45 }, { "реал", 30 },  { "real", 37 },     { "тайм", 40 },
                                        { "time", 50 }, { "мерч", 20 },  { "merch", 30 }, { "деплоя", 5 },    { "деплой", 5 },
                                        { "deploy", 36 }, { "code", 40 }, { "код", 30 },  { "диджитал", 9 }, { "digital", 45 } };
    static uint8_t table[SPELL_HEAD + 3 * SPELL_MAX];
    const size_t   size = spelling_table(table, typed, (int) (sizeof(typed) / sizeof(typed[0])));
    uint8_t        scripts[MK_NT];
    for (int i = 0; i < MK_NT; ++i) {
        const unsigned char last = i == END ? '.' : (unsigned char) pieces[i][strlen(pieces[i]) - 1];
        scripts[i] = last >= 0x80u ? ORE_SCRIPT_CYR_RU : last >= 'a' && last <= 'z' ? ORE_SCRIPT_LATIN_ASCII : ORE_SCRIPT_NEUTRAL;
    }
    static marks_case c;
    marks_model(&c, pieces, 23);
    c.m.vocab.tok_script = scripts;
    CHECK(ore_session_set_spelling(&c.s, table, size), "taught: refused a good table");

    static const int latin[MK_NT] = { [KLOD_R] = CLOUD, [BIG_KLOD] = CLOUD, [REAL_R] = REAL,       [TIME_R] = TIME,
                                      [MERCH_R] = MERCH, [DEPLO_R] = DEPLOY, [CODE_R] = CODE,       [DIGITAL_R] = DIGITAL };
    enum { MOST = 8, ONE = 4 };
    static const struct {
        const char * what;
        const char * forms[ONE];
        int          no_endings, before, after;
        int          ids[MOST];
        const char * text;
    } takes[] = {
        // What went wrong, and that the step still does its work beside it.
        { "nothing taught", { NULL }, 0, 0, 0, { SHOW, KLOD_R, SHOW, DIGITAL_R }, " покажи cloud покажи digital" },
        { "a taught word", { "клод" }, 0, 0, 0, { SHOW, KLOD_R, SHOW, DIGITAL_R }, " покажи клод покажи digital" },
        { "one of several", { "сентри", "Claude", "клод" }, 0, 0, 0, { KLOD_R, SHOW, REAL_R }, " клод покажи real" },
        // Large and small letters, white space around it, "ё" for "е".
        { "a form in large letters", { " КЛОД\t" }, 0, 0, 0, { SHOW, KLOD_R }, " покажи клод" },
        { "a word in large letters", { "клод" }, 0, 0, 0, { BIG_KLOD, SHOW }, " Клод покажи" },
        { "a form with ё", { "мёрч" }, 0, 0, 0, { SHOW, MERCH_R }, " покажи мерч" },
        { "a capital Ё", { "МЁРЧ" }, 0, 0, 0, { SHOW, MERCH_R }, " покажи мерч" },
        // Endings, where the entry takes them. "Й" gives way to one.
        { "without its ending", { "Claude" }, 0, 0, 0, { KLOD_R, A_R, SHOW }, " cloud. покажи" },
        { "an ending", { "клод" }, 0, 0, 0, { KLOD_R, A_R, SHOW }, " клода покажи" },
        { "an entry without endings", { "клод" }, 1, 0, 0, { KLOD_R, A_R, SHOW }, " cloud. покажи" },
        { "another entry with them", { "деплой", "клод" }, 0, 0, 0, { KLOD_R, A_R, SHOW, DEPLO_R, YA_R }, " клода покажи деплоя" },
        { "й", { "деплой" }, 0, 0, 0, { DEPLO_R, YI_R, SHOW, KLOD_R }, " деплой покажи cloud" },
        { "й without endings", { "деплой" }, 1, 0, 0, { DEPLO_R, YA_R, SHOW, DEPLO_R, YI_R }, " deploy. покажи деплой" },
        { "no ending of a noun", { "клод" }, 0, 0, 0, { KLOD_R, YI_R, SHOW }, " cloud. покажи" },
        // Whole words only.
        { "the inside of a word", { "лод", "кло", "од" }, 0, 0, 0, { SHOW, KLOD_R }, " покажи cloud" },
        { "a longer word", { "клодик" }, 0, 0, 0, { SHOW, KLOD_R }, " покажи cloud" },
        { "half of a word with a hyphen", { "код" }, 0, 0, 0, { KLOD_R, DASH, CODE_R, SHOW }, " клод-код покажи" },
        { "a word with a hyphen", { "клод-код" }, 0, 0, 0, { KLOD_R, DASH, CODE_R, SHOW, KLOD_R }, " клод-код покажи cloud" },
        { "a hyphen where none was heard", { "реал-тайм" }, 0, 0, 0, { SHOW, REAL_R, TIME_R }, " покажи real time" },
        // Several words, and each of them alone.
        { "only the first of two", { "реал" }, 0, 0, 0, { REAL_R, TIME_R, SHOW }, " реал time покажи" },
        { "only the second of two", { "тайм" }, 0, 0, 0, { REAL_R, TIME_R, SHOW }, " real тайм покажи" },
        { "a phrase", { "реал  тайм" }, 0, 0, 0, { REAL_R, TIME_R, SHOW, REAL_R }, " реал тайм покажи real" },
        { "its first word, and another", { "реал клод" }, 0, 0, 0, { REAL_R, TIME_R, SHOW }, " real time покажи" },
        { "a pause inside", { "реал тайм" }, 0, 0, 0, { REAL_R, STOP, TIME_R, STOP }, " реал. тайм." },
        { "a comma inside", { "реал тайм" }, 0, 0, 0, { SHOW, REAL_R, COMMA, TIME_R }, " покажи real, time" },
        { "a phrase in two alphabets", { "real тайм" }, 0, 0, 0, { SHOW, REAL, TIME_R }, " покажи real тайм" },
        { "the longer of two", { "реал", "реал тайм" }, 0, 0, 0, { REAL_R, TIME_R, SHOW, TIME_R }, " реал тайм покажи time" },
        // A recording that was cut between two words of a phrase.
        { "a whole take ends", { "диджитал реал тайм" }, 0, 0, 0, { SHOW, DIGITAL_R }, " покажи digital" },
        { "the take goes on", { "диджитал реал тайм" }, 0, 0, 1, { DIGITAL_R, SHOW, DIGITAL_R }, " digital покажи диджитал" },
        { "in the middle of a phrase", { "диджитал реал тайм" }, 0, 1, 1, { REAL_R }, " реал" },
        { "the take went before", { "диджитал реал тайм" }, 0, 1, 0, { REAL_R, TIME_R, A_R, SHOW, REAL_R, TIME_R },
          " реал тайма покажи real time" },
        { "the take went before, without it", { "диджитал реал тайм" }, 0, 0, 0, { REAL_R, TIME_R, SHOW }, " real time покажи" },
        { "something else follows the cut", { "диджитал реал тайм" }, 0, 1, 1, { TIME_R, SHOW, REAL_R, SHOW },
          " тайм покажи real покажи" },
        // What a caller may hand over by mistake.
        { "nothing in it", { "", " \t", "...", NULL }, 0, 0, 0, { SHOW, KLOD_R }, " покажи cloud" },
        { "broken letters", { "\xD0", "\xD0\xBA\xD0", "\xFF\xFE клод", "клод\xF0\x9F" }, 0, 0, 0, { SHOW, KLOD_R }, " покажи cloud" },
        { "broken letters beside a good form", { "\xD0", "\xF4\x90\x80\x80", "\xC0\x80", "клод" }, 0, 1, 1, { SHOW, KLOD_R, SHOW },
          " покажи клод покажи" },
    };
    for (size_t k = 0; k < sizeof(takes) / sizeof(takes[0]); ++k) {
        int   n = 0, other[MOST];
        float near[MOST];
        for (; n < MOST && takes[k].ids[n] != END; ++n) {
            other[n] = latin[takes[k].ids[n]] ? latin[takes[k].ids[n]] : -1;
            near[n]  = 3.0f;
        }
        spelling_say(&c, takes[k].ids, n, other, near);
        // A look in Latin letters has no Russian ending. A full stop is next best there.
        for (int i = 0; i < n; ++i) {
            const int id = takes[k].ids[i];
            if (id == A_R || id == YA_R || id == YI_R) c.frames[i * MK_STEP][STOP] = 9.0f;
        }
        teach(&c, takes[k].forms, ONE, !takes[k].no_endings);
        c.s.went_before = takes[k].before;
        c.s.goes_on     = takes[k].after;
        ore_usual_spelling(&c.s);
        MARKS_ARE(takes[k].text, takes[k].what);
    }
    c.s.went_before = c.s.goes_on = 0;

    // One list takes the place of the other, and none leaves nothing.
    const int   take[2] = { SHOW, KLOD_R }, other[2] = { -1, CLOUD };
    const float near[2] = { 0, 3 };
    const char * first[] = { "клод" }, *second[] = { "реал" };
    teach(&c, first, 1, 1);
    teach(&c, second, 1, 1);
    spelling_say(&c, take, 2, other, near);
    ore_usual_spelling(&c.s);
    MARKS_ARE(" покажи cloud", "a rule that was changed");
    teach(&c, first, 1, 1);
    CHECK(ore_session_set_taught(&c.s, NULL, 1) == ORE_ERR_INVALID && ore_session_set_taught(&c.s, NULL, -1) == ORE_ERR_INVALID &&
              ore_session_set_taught(NULL, NULL, 0) == ORE_ERR_INVALID,
          "taught: took what is no list");
    ore_session_set_cut(NULL, 1, 1);
    spelling_say(&c, take, 2, other, near);
    ore_usual_spelling(&c.s);
    MARKS_ARE(" покажи клод", "a list that was refused changes nothing");
    CHECK(ore_session_set_taught(&c.s, NULL, 0) == ORE_OK && !c.s.taught, "taught: not cleared");
    spelling_say(&c, take, 2, other, near);
    ore_usual_spelling(&c.s);
    MARKS_ARE(" покажи cloud", "a rule that was deleted");

    // Thousands of entries, and one with more letters than any take has.
    enum { MANY = 10000, LONG = 1 << 20 };
    ore_taught_form * many  = (ore_taught_form *) malloc(sizeof(*many) * MANY);
    char(*names)[32]        = malloc(sizeof(*names) * MANY);
    char * endless          = (char *) malloc(LONG + 1);
    CHECK(many && names && endless, "taught: out of memory");
    if (many && names && endless) {
        for (int i = 0; i < MANY; ++i) {
            snprintf(names[i], sizeof(names[i]), "%s %d", i % 2 ? "клод" : "покажи клод", i);
            many[i] = (ore_taught_form) { names[i], 1 };
        }
        for (int i = 0; i < LONG; ++i) endless[i] = "кл"[i % 4];
        endless[LONG] = 0;
        many[7].text  = endless;
        CHECK(ore_session_set_taught(&c.s, many, MANY) == ORE_OK, "taught: thousands not set");
        spelling_say(&c, take, 2, other, near);
        ore_usual_spelling(&c.s);
        MARKS_ARE(" покажи cloud", "thousands of others");
        many[MANY / 2].text = "клод";
        CHECK(ore_session_set_taught(&c.s, many, MANY) == ORE_OK, "taught: thousands not set");
        spelling_say(&c, take, 2, other, near);
        ore_usual_spelling(&c.s);
        MARKS_ARE(" покажи клод", "one of thousands");
    }
    free(many);
    free(names);
    free(endless);
    marks_free(&c);
}

static void test_spelling_digits(void) {
    enum {
        RU, LATIN, FIFTEEN, SIXTEEN, REVERSED, EXTRA, ONE, FIVE, SIX, UNK,
        COMMA, POINT, TIME, SLASH, DASH, PERCENT, MINUS, PLUS, SIGN, HALF, AND_R, ROID_R, HYPHENATED
    };
    static const char * pieces[MK_NT] = {
        "▁андроид", "▁Android", "▁15", "▁16", "▁51", "▁155", "▁1", "▁5", "▁6", "<unk>",
        "▁1,5", "▁1.5", "▁1:5", "▁1/5", "▁1-5", "▁15%", "▁−15", "▁+15", "▁-", "▁.5",
        "▁анд", "▁роид", "▁анд-роид", ".", "<blank>",
    };
    uint8_t scripts[MK_NT] = { ORE_SCRIPT_CYR_RU, ORE_SCRIPT_LATIN_ASCII };
    scripts[AND_R] = scripts[ROID_R] = scripts[HYPHENATED] = ORE_SCRIPT_CYR_RU;
    static const typed_word typed[] = { { "андроид", 62 }, { "android", 72 + 128 } };
    static uint8_t table[SPELL_HEAD + 3 * SPELL_MAX];
    static marks_case c;
    marks_model(&c, pieces, UNK);
    c.m.vocab.tok_script = scripts;
    const size_t size = spelling_table(table, typed, 2);
    CHECK(ore_session_set_spelling(&c.s, table, size), "spelling: version table refused");

    // Let the second look hear a different ending after choosing the Latin name.
    const int   latin[] = { LATIN, -1, -1 };
    const float gap[]   = { 3, 0, 0 };
    const struct {
        int heard, other, tail;
        const char * want;
    } cases[] = {
        { FIFTEEN, SIXTEEN, MK_BLANK, " андроид 15" },
        { FIFTEEN, MK_BLANK, MK_BLANK, " андроид 15" },
        { MK_BLANK, FIFTEEN, MK_BLANK, " андроид" },
        { FIFTEEN, REVERSED, MK_BLANK, " андроид 15" },
        { FIFTEEN, EXTRA, MK_BLANK, " андроид 15" },
        { FIFTEEN, ONE, SIX, " андроид 15" },
        { FIFTEEN, ONE, FIVE, " Android 1 5" },
        { FIFTEEN, FIFTEEN, MK_BLANK, " Android 15" },
        { MK_BLANK, MK_BLANK, MK_BLANK, " Android" },
        { COMMA, FIFTEEN, MK_BLANK, " андроид 1,5" },
        { POINT, FIFTEEN, MK_BLANK, " андроид 1.5" },
        { TIME, FIFTEEN, MK_BLANK, " андроид 1:5" },
        { SLASH, FIFTEEN, MK_BLANK, " андроид 1/5" },
        { DASH, FIFTEEN, MK_BLANK, " андроид 1-5" },
        { FIFTEEN, COMMA, MK_BLANK, " андроид 15" },
        { COMMA, ONE, HALF, " андроид 1,5" },
        { POINT, ONE, HALF, " андроид 1.5" },
        { PERCENT, ONE, FIVE, " андроид 15%" },
        { MINUS, ONE, FIVE, " андроид −15" },
        { FIFTEEN, SIGN, FIFTEEN, " андроид 15" },
        { PLUS, ONE, FIVE, " андроид +15" },
        { COMMA, COMMA, MK_BLANK, " Android 1,5" },
    };
    for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); ++i) {
        const int heard[] = { RU, cases[i].heard, MK_BLANK };
        spelling_say(&c, heard, 3, latin, gap);
        c.frames[MK_STEP][cases[i].other]    = 11.f;
        c.frames[2 * MK_STEP][cases[i].tail] = 11.f;
        ore_usual_spelling(&c.s);
        CHECK(strcmp(marks_text(&c), cases[i].want) == 0, "spelling: version %zu: got \"%s\", expected \"%s\"",
              i, marks_text(&c), cases[i].want);
    }

    // A space or hyphen inside the name is not a mark in the number.
    const int split[] = { AND_R, ROID_R, FIFTEEN }, hyphen[] = { HYPHENATED, MK_BLANK, FIFTEEN };
    spelling_say(&c, split, 3, latin, gap);
    c.frames[MK_STEP][MK_BLANK] = 11.f;
    ore_usual_spelling(&c.s);
    MARKS_ARE(" Android 15", "split name beside a number");
    spelling_say(&c, hyphen, 3, latin, gap);
    ore_usual_spelling(&c.s);
    MARKS_ARE(" Android 15", "hyphenated name beside a number");

    // Protect the version in the person's rule. Its neighbour can still
    // change script, but a second look cannot turn it into the taught version.
    const char * forms[] = { "андроид 15" };
    teach(&c, forms, 1, 0);
    const int taught[] = { RU, FIFTEEN, MK_BLANK };
    spelling_say(&c, taught, 3, latin, gap);
    ore_usual_spelling(&c.s);
    MARKS_ARE(" андроид 15", "taught name and number");

    const int other[] = { RU, SIXTEEN, MK_BLANK };
    spelling_say(&c, other, 3, latin, gap);
    ore_usual_spelling(&c.s);
    MARKS_ARE(" Android 16", "same name with an untaught number");

    spelling_say(&c, other, 3, latin, gap);
    c.frames[MK_STEP][FIFTEEN] = 11.f;
    ore_usual_spelling(&c.s);
    MARKS_ARE(" андроид 16", "a different number cannot become the taught one");
    marks_free(&c);
}

static void test_vad_api(void) {
    // NULL and invalid-argument checks.
    CHECK(ore_model_has_vad(NULL) == 0, "vad: NULL model must report has_vad=0");
    CHECK(ore_model_vad_threshold(NULL) == 0.0f, "vad: NULL model threshold must be 0");
    CHECK(ore_model_vad_frame_samples(NULL) == 0, "vad: NULL model frame_samples must be 0");
    int nf = 99;
    float dummy_pcm[3200];
    memset(dummy_pcm, 0, sizeof dummy_pcm);
    CHECK(ore_session_vad_probs(NULL, dummy_pcm, 3200, NULL, 0, &nf) == ORE_ERR_INVALID && nf == 0,
          "vad: NULL session must return ORE_ERR_INVALID and zero out_n_frames");

    // Synthetic mini-model with VAD head disabled first, then enabled.
    enum { NMELS = 16, SUBCH = 4, D = 8, DFF = 16, VH = 4, VK = 3 };
    struct ore_model m;
    memset(&m, 0, sizeof m);
    m.d_model        = D;
    m.d_ff           = DFF;
    m.n_mels         = NMELS;
    m.sub_ch         = SUBCH;
    m.length_masking = 1;
    CHECK(ore_mel_init(&m.mel, 16000, 512, 400, 160, NMELS, 0.0f, 8000.0f, 0.97f), "vad: mel init failed");

    const size_t n_flat = (size_t) SUBCH * (NMELS / 8);
    float * z_c0w  = (float *) calloc((size_t) SUBCH * 9, sizeof(float));
    float * z_c0b  = (float *) calloc((size_t) SUBCH, sizeof(float));
    float * z_c2t  = (float *) calloc((size_t) 9 * SUBCH, sizeof(float));
    float * z_c2b  = (float *) calloc((size_t) SUBCH, sizeof(float));
    float * z_c3w  = (float *) calloc((size_t) SUBCH * SUBCH, sizeof(float));
    float * z_c3b  = (float *) calloc((size_t) SUBCH, sizeof(float));
    float * z_c5t  = (float *) calloc((size_t) 9 * SUBCH, sizeof(float));
    float * z_c5b  = (float *) calloc((size_t) SUBCH, sizeof(float));
    float * z_c6w  = (float *) calloc((size_t) SUBCH * SUBCH, sizeof(float));
    float * z_c6b  = (float *) calloc((size_t) SUBCH, sizeof(float));
    float * z_pow  = (float *) calloc((size_t) D * n_flat, sizeof(float));
    float * z_pob  = (float *) calloc((size_t) D, sizeof(float));
    float * z_vpw  = (float *) calloc((size_t) VH * D, sizeof(float));
    float * z_vpb  = (float *) calloc((size_t) VH, sizeof(float));
    float * z_vcw  = (float *) calloc((size_t) VH * VH * VK, sizeof(float));
    float * z_vcb  = (float *) calloc((size_t) VH, sizeof(float));
    float * z_vow  = (float *) calloc((size_t) VH, sizeof(float));

    m.c0w.type = ORE_T_F32; m.c0w.data = (const uint8_t *) z_c0w;
    m.c0b.type = ORE_T_F32; m.c0b.data = (const uint8_t *) z_c0b;
    m.c2_t     = z_c2t;
    m.c2b.type = ORE_T_F32; m.c2b.data = (const uint8_t *) z_c2b;
    m.c3w.type = ORE_T_F32; m.c3w.data = (const uint8_t *) z_c3w;
    m.c3b.type = ORE_T_F32; m.c3b.data = (const uint8_t *) z_c3b;
    m.c5_t     = z_c5t;
    m.c5b.type = ORE_T_F32; m.c5b.data = (const uint8_t *) z_c5b;
    m.c6w.type = ORE_T_F32; m.c6w.data = (const uint8_t *) z_c6w;
    m.c6b.type = ORE_T_F32; m.c6b.data = (const uint8_t *) z_c6b;
    m.pre_out_w.type = ORE_T_F32; m.pre_out_w.data = (const uint8_t *) z_pow;
    m.pre_out_b.type = ORE_T_F32; m.pre_out_b.data = (const uint8_t *) z_pob;

    ore_session * s = ore_session_open(&m, 1);
    CHECK(s != NULL, "vad: session open failed");
    ore_session_wake_gpu(s);
    ore_session_prewarm_gpu(s);
    ore_session_trim(s);
    ore_session_wake_gpu(s);
    ore_session_prewarm_gpu(s);

    // Without VAD head: has_vad == 0, vad_probs returns ORE_ERR_INVALID.
    CHECK(ore_model_has_vad(&m) == 0, "vad: model without head must report 0");
    CHECK(ore_session_vad_probs(s, dummy_pcm, 3200, NULL, 0, &nf) == ORE_ERR_INVALID,
          "vad: model without head must return ORE_ERR_INVALID");

    // Enable VAD head with known weights: zero proj/ctx weights, ctx_b = 1.0,
    // out_w = 0.25, out_b = 0.5 -> every frame has logit = 0.5 + VH * 0.25 * silu(1.0).
    for (int i = 0; i < VH; ++i) {
        z_vcb[i] = 1.0f;
        z_vow[i] = 0.25f;
    }
    m.has_vad       = 1;
    m.vad_hidden    = VH;
    m.vad_kernel    = VK;
    m.vad_proj_w    = z_vpw;
    m.vad_proj_b    = z_vpb;
    m.vad_ctx_w     = z_vcw;
    m.vad_ctx_b     = z_vcb;
    m.vad_out_w     = z_vow;
    m.vad_out_b     = 0.5f;
    m.vad_threshold = 0.5f;

    CHECK(ore_model_has_vad(&m) == 1, "vad: model with head must report 1");
    CHECK(fabsf(ore_model_vad_threshold(&m) - 0.5f) < 1e-6f, "vad: threshold mismatch");
    CHECK(ore_model_vad_frame_samples(&m) == 1280, "vad: frame_samples=%d expected 1280",
          ore_model_vad_frame_samples(&m));

    // Too-short clip (< 3 mel frames, i.e., < 320 samples) -> ORE_OK, 0 frames.
    float out[16];
    nf = 7;
    CHECK(ore_session_vad_probs(s, dummy_pcm, 160, out, 16, &nf) == ORE_OK && nf == 0,
          "vad: short clip should return ORE_OK with 0 frames (got %d)", nf);

    // Seed sentinel timings to prove ore_session_vad_probs preserves ore_last_timings().
    s->t_mel = 1.25;
    s->t_encode = 2.50;
    s->t_decode = 3.75;

    // 1.0 s clip (16000 samples) -> len0=100, len1=50, len2=25, len3=13 valid frames.
    float clip[16000];
    for (int i = 0; i < 16000; ++i) clip[i] = 0.2f * sinf((float) i * 0.05f);
    CHECK(ore_session_vad_probs(s, clip, 16000, out, 16, &nf) == ORE_OK, "vad: 1s clip failed");
    CHECK(nf == 13, "vad: expected 13 frames for 1s clip, got %d", nf);
    const float silu1 = 1.0f / (1.0f + expf(-1.0f));
    const float want_p = 1.0f / (1.0f + expf(-(0.5f + (float) VH * 0.25f * silu1)));
    for (int i = 0; i < nf && i < 16; ++i) {
        CHECK(fabsf(out[i] - want_p) < 1e-4f, "vad: frame %d prob %.5f want %.5f", i, out[i], want_p);
    }

    // Timings from last ore_run must be untouched.
    ore_timings tm;
    ore_last_timings(s, &tm);
    CHECK(tm.mel_ms == 1.25 && tm.encode_ms == 2.50 && tm.decode_ms == 3.75,
          "vad: ore_last_timings was mutated (%.2f, %.2f, %.2f)", tm.mel_ms, tm.encode_ms, tm.decode_ms);

    // Truncated buffer (`max_frames < nf`) still reports total frame count in `*out_n_frames`.
    float small_out[4] = { -1, -1, -1, -1 };
    int nf2 = 0;
    CHECK(ore_session_vad_probs(s, clip, 16000, small_out, 4, &nf2) == ORE_OK && nf2 == 13,
          "vad: truncated output should still report full frame count 13 (got %d)", nf2);
    CHECK(fabsf(small_out[3] - want_p) < 1e-4f, "vad: truncated slot 3 wrong");

    // Abort callback stops VAD cleanly with ORE_ERR_ABORTED.
    int aborts = 0;
    ore_session_set_abort(s, always_abort_cb, &aborts);
    CHECK(ore_session_vad_probs(s, clip, 16000, out, 16, &nf2) == ORE_ERR_ABORTED && aborts > 0,
          "vad: abort callback did not return ORE_ERR_ABORTED");
    ore_session_set_abort(s, NULL, NULL);

    ore_session_close(s);
    ore_mel_free(&m.mel);
    free(z_c0w); free(z_c0b); free(z_c2t); free(z_c2b);
    free(z_c3w); free(z_c3b); free(z_c5t); free(z_c5b);
    free(z_c6w); free(z_c6b); free(z_pow); free(z_pob);
    free(z_vpw); free(z_vpb); free(z_vcw); free(z_vcb); free(z_vow);
}

// A letter that stands alone: heard clearly, or hardly more likely than nothing.
static void letters_weak(marks_case * c, int word) { c->frames[word * MK_STEP][MK_BLANK] = 9.5f; }

static void letters_say(marks_case * c, const int * ids, int n) {
    marks_say(c, ids, n);
    // One frame at a time, so no path steps over a word for free.
    for (int t = 0; t < n * MK_STEP; ++t) c->frames[t][MK_NT + 1] = 12.0f;
}

static void test_stray_letters(void) {
    enum {
        THE, AND, THINK, WIDE, S_, F_, X_, M_, BIG_F, FOUR, DF, DAS, IST, COMMA, STOP, A_, O_, SMA, RT, DIGIT, V_, W_
    };
    static const char * pieces[MK_NT] = {
        "\xE2\x96\x81the", "\xE2\x96\x81" "and", "\xE2\x96\x81think", "\xE2\x96\x81wide", "\xE2\x96\x81s",
        "\xE2\x96\x81" "f",  "\xE2\x96\x81x",  "\xE2\x96\x81m",     "\xE2\x96\x81" "F", "\xE2\x96\x81" "four",
        "\xE2\x96\x81" "df", "\xE2\x96\x81" "das", "\xE2\x96\x81ist", ",",               ".",
        "\xE2\x96\x81" "a",  "\xE2\x96\x81o",  "\xE2\x96\x81sma",   "rt",                "\xE2\x96\x81" "4",
        "\xE2\x96\x81v",    "\xE2\x96\x81w",            "r2",               "r3",                "<blank>",
    };
    enum { H = 4 };
    uint32_t     lens[MK_NT];
    uint8_t      types[MK_NT];
    static float zeros[MK_J * MK_J], eye[MK_J * MK_J];
    for (int i = 0; i < MK_NT; ++i) {
        lens[i]  = (uint32_t) strlen(pieces[i]);
        types[i] = i == MK_BLANK ? 3 : 1;
    }
    for (int i = 0; i < MK_J; ++i) eye[i * MK_J + i] = 1.0f;
    static marks_case c;
    memset(&c, 0, sizeof c);
    c.m.pred_hidden = H;
    c.m.pred_layers = 1;
    c.m.joint_hidden = c.m.joint_n = MK_J;
    c.m.n_token_cls = c.m.vocab.n_tokens = MK_NT;
    c.m.blank_id        = MK_BLANK;
    c.m.n_dur           = MK_ND;
    c.m.max_symbols     = 10;
    c.m.vocab.piece     = pieces;
    c.m.vocab.piece_len = lens;
    c.m.vocab.type      = types;
    c.m.vocab.unk_id    = -1;
    for (int i = 0; i < MK_ND; ++i) c.m.durations[i] = i;
    c.m.embed.f32 = c.m.lstm_wx[0].f32 = c.m.lstm_wh[0].f32 = c.m.pred_w.f32 = zeros;
    c.m.lstm_b = c.m.pred_b = c.m.out_b = zeros;
    c.m.out_w.f32 = eye;
    c.s.m         = &c.m;
    c.s.k         = &ore_kernels_generic;
    c.s.n_threads = c.s.beam_width = 1;

    // A weak letter goes and the words around it keep their times.
    const int line[8] = { THE, AND, F_, WIDE, THINK, S_, SMA, RT };
    letters_say(&c, line, 8);
    letters_weak(&c, 2);
    ore_drop_stray_letters(&c.s);
    MARKS_ARE(" the and wide think s smart", "a stray letter between two words");
    CHECK(c.s.dec.n_raw == 7 && c.s.dec.raw[1].step == MK_STEP && c.s.dec.raw[2].step == 3 * MK_STEP &&
              c.s.dec.raw[2].duration == 2,
          "letters: a word next to a stray letter moved");
    // Somebody taught it.
    const char * lone[] = { "F" };
    letters_say(&c, line, 8);
    letters_weak(&c, 2);
    letters_weak(&c, 5);
    teach(&c, lone, 1, 1);
    ore_drop_stray_letters(&c.s);
    MARKS_ARE(" the and f wide think smart", "a letter that a dictionary looks for");
    CHECK(ore_session_set_taught(&c.s, NULL, 0) == ORE_OK, "letters: not cleared");
    // The broken-off start of the next word, a word of two pieces.
    letters_say(&c, line, 8);
    letters_weak(&c, 5);
    ore_drop_stray_letters(&c.s);
    MARKS_ARE(" the and f wide think smart", "the start of the next word");
    // The word after the letter may be the last one of a take or of a window.
    const int ending[4] = { THE, AND, F_, WIDE };
    letters_say(&c, ending, 4);
    letters_weak(&c, 2);
    ore_drop_stray_letters(&c.s);
    MARKS_ARE(" the and wide", "a stray letter before the last word");
    // Words that Voice Lock found in another encoding of a gap are not in these
    // frames, so nothing can be said about a letter among them or before them.
    for (int from = 2; from < 4; ++from) {
        letters_say(&c, line, 8);
        letters_weak(&c, 2);
        letters_weak(&c, 5);
        c.s.dec.other_from = from;
        c.s.dec.other_to   = 5;
        ore_drop_stray_letters(&c.s);
        MARKS_ARE(" the and f wide think smart", "a letter from another encoding");
    }
    c.s.dec.other_from = c.s.dec.other_to = 0;
    // Letters that were said stay: "the x wide".
    const int said[6] = { AND, THE, X_, WIDE, THINK, THE };
    letters_say(&c, said, 6);
    ore_drop_stray_letters(&c.s);
    MARKS_ARE(" and the x wide think the", "a letter said by its name");

    // A word begun twice, and a letter that is the noun after "the".
    const int twice[6] = { AND, THE, W_, WIDE, THINK, THE };
    letters_say(&c, twice, 6);
    letters_weak(&c, 2);
    ore_drop_stray_letters(&c.s);
    MARKS_ARE(" and the wide think the", "a word begun twice after \"the\"");
    const int noun[6] = { AND, THE, F_, THINK, THE, WIDE };
    letters_say(&c, noun, 6);
    letters_weak(&c, 2);
    ore_drop_stray_letters(&c.s);
    MARKS_ARE(" and the f think the wide", "a letter after \"the\"");

    // The same letter again and again is weighed as one.
    const int again[7] = { THE, AND, F_, F_, F_, WIDE, THINK };
    letters_say(&c, again, 7);
    for (int i = 2; i < 5; ++i) c.frames[i * MK_STEP][MK_BLANK] = 10.0f;
    ore_drop_stray_letters(&c.s);
    MARKS_ARE(" the and wide think", "one letter three times");
    letters_say(&c, again, 7);
    letters_weak(&c, 2);
    ore_drop_stray_letters(&c.s);
    MARKS_ARE(" the and f f f wide think", "one weak letter of three");

    // Letters of a name, beside a number, a name without a vowel, a mark or a
    // capital, and the first and the last word stay however weak they are.
    static const struct {
        int          ids[7];
        const char * text;
    } kept[] = {
        { { THE, AND, X_, M_, S_, WIDE, THINK }, " the and x m s wide think" },
        { { THE, AND, F_, FOUR, THINK, THE, WIDE }, " the and f four think the wide" },
        { { THE, AND, DIGIT, F_, WIDE, THINK, THE }, " the and 4 f wide think the" },
        { { THE, AND, DF, S_, WIDE, THINK, THE }, " the and df s wide think the" },
        { { THE, AND, F_, COMMA, WIDE, THINK, THE }, " the and f, wide think the" },
        { { THE, AND, BIG_F, WIDE, THINK, THE, WIDE }, " the and F wide think the wide" },
        { { THE, AND, A_, WIDE, THINK, THE, WIDE }, " the and a wide think the wide" },
        { { AND, THE, WIDE, V_, THINK, THE, WIDE }, " and the wide v think the wide" },
        { { S_, THE, WIDE, AND, THINK, THE, F_ }, " s the wide and think the f" },
        { { DAS, IST, F_, DAS, IST, DAS, IST }, " das ist f das ist das ist" },
    };
    for (size_t k = 0; k < sizeof(kept) / sizeof(kept[0]); ++k) {
        letters_say(&c, kept[k].ids, 7);
        for (int i = 0; i < 7; ++i) letters_weak(&c, i);
        ore_drop_stray_letters(&c.s);
        MARKS_ARE(kept[k].text, "a letter that may be meant");
    }

    // Taught words, frames that are gone, and the switch.
    const char * taught[] = { "f" };
    CHECK(ore_session_set_vocabulary(&c.s, taught, 1) == ORE_OK, "letters: set vocabulary failed");
    letters_say(&c, line, 8);
    letters_weak(&c, 2);
    letters_weak(&c, 5);
    ore_drop_stray_letters(&c.s);
    MARKS_ARE(" the and f wide think smart", "a taught letter");
    CHECK(ore_session_set_vocabulary(&c.s, NULL, 0) == ORE_OK, "letters: clear vocabulary failed");
    letters_say(&c, line, 8);
    letters_weak(&c, 2);
    c.s.dec.last_proj = NULL;
    ore_drop_stray_letters(&c.s);
    MARKS_ARE(" the and f wide think s smart", "no frames");
    letters_say(&c, line, 8);
    letters_weak(&c, 2);
    ore_session_set_marks(&c.s, 0);
    ore_drop_stray_letters(&c.s);
    MARKS_ARE(" the and f wide think s smart", "switched off");
    ore_session_set_marks(&c.s, 1);
    c.s.dec.n_raw = 0;
    ore_drop_stray_letters(&c.s);
    CHECK(c.s.dec.n_raw == 0, "letters: an empty take was changed");

    ore_dec * d      = &c.s.dec;
    ore_buf * bufs[] = { &d->pred_proj, &d->state,    &d->logits,   &d->probs,       &d->boosted, &d->gates, &d->recur,
                         &d->act,       &d->x,        &d->span_act, &d->span_log,    &d->span_pre_hc, &d->span_pre_p0 };
    for (size_t i = 0; i < sizeof(bufs) / sizeof(bufs[0]); ++i) ore_free(bufs[i]->p);
    ore_qact_free(&d->span_qact);
    ore_span_free(d);
    ore_boost_free(d->boost);
    free(d->raw);
    free(d->pm_slot);
}

// Words the speaker did not mean: one value of a frame says so here.
static void test_crossing_out(void) {
    enum { WE, WE_, SHOULD, WAIT, COMMA, STOP, LIKE, LIKE_, THE, BIG, PARIS, IN, FOUR, NOT, UH, OK_, HOUR, AN, NT, TEN, F_, SCRATCH, ITS, TY };
    static const char * pieces[MK_NT] = {
        "\xE2\x96\x81we",    "\xE2\x96\x81We",          "\xE2\x96\x81should", "\xE2\x96\x81wait", ",",
        ".",                 "\xE2\x96\x81like",        "\xE2\x96\x81Like",   "\xE2\x96\x81the",  "\xE2\x96\x81" "big",
        "\xE2\x96\x81Paris", "\xE2\x96\x81in",          "\xE2\x96\x81" "4",   "\xE2\x96\x81not",  "\xE2\x96\x81uh",
        "\xE2\x96\x81Okay",  "\xE2\x96\x81hour",        "\xE2\x96\x81" "an",  "n't",              "\xE2\x96\x81ten",
        "\xE2\x96\x81" "f",  "\xE2\x96\x81scratch",     "\xE2\x96\x81it's",  "\xE2\x96\x81ты",               "<blank>",
    };
    enum { SAYS = MK_J - 1 };
    static int8_t weight[MK_J];
    weight[SAYS]                   = 100;
    static const ore_word_row row = { weight, 0.01f, -0.5f, 0.0f };
    static marks_case          c;
    marks_model(&c, pieces, -1);
    c.m.not_meant = &row;
    ore_session_set_crossing_out(&c.s, 1);
    // `go` has a letter for every token: x = the frames say that it was not meant.
    static const struct {
        int          ids[10];
        const char * go;
        const char * text;
    } takes[] = {
        // Both commas of a filler inside a sentence go with it, one stays after an opening word.
        { { WE_, SHOULD, COMMA, LIKE, COMMA, WAIT, STOP }, "...x...", " We should wait." },
        { { OK_, COMMA, LIKE, COMMA, WE, WAIT, STOP }, "..x....", " Okay, we wait." },
        { { WE_, SHOULD, LIKE, WAIT, STOP }, "..x..", " We should wait." },
        // Of a repeat the last copy stays, with the comma before it.
        { { IN, PARIS, COMMA, THE, THE, BIG, STOP }, "...x...", " in Paris, the big." },
        { { WE, SHOULD, COMMA, WE, SHOULD, WAIT, STOP }, "xx.....", " we should wait." },
        { { IN, FOUR, FOUR, STOP }, ".x..", " in 4." },
        // A word that was begun, broken off and said again stays once, two numbers stay two.
        { { WE_, SHOULD, COMMA, LIKE, COMMA, SHOULD, WAIT, STOP }, "...x....", " We should wait." },
        { { WE_, SHOULD, LIKE, WE, SHOULD, WAIT, STOP }, "..x....", " We should wait." },
        { { WE_, WAIT, STOP, LIKE_, WAIT, STOP }, "...x..", " We wait. wait." },
        { { IN, FOUR, THE, FOUR, STOP }, "..x..", " in 4 4." },
        // The end of a sentence stays, and the next one opens it with a capital.
        { { WE_, WAIT, COMMA, LIKE, STOP }, "...x.", " We wait." },
        { { LIKE_, COMMA, WE, WAIT, STOP }, "x....", " We wait." },
        { { WE_, WAIT, STOP, LIKE_, COMMA, WE, WAIT, STOP }, "...x....", " We wait. We wait." },
        // What must not get lost: a name, a number, a "not", a guess, and a hum is not ours.
        { { WE, WAIT, IN, PARIS, STOP }, "...x.", " we wait in Paris." },
        { { WE, WAIT, FOUR, STOP }, "..x.", " we wait 4." },
        { { WE, WAIT, TEN, STOP }, "..x.", " we wait ten." },
        { { WE, SHOULD, NOT, WAIT, STOP }, "xxx..", " we should not wait." },
        { { WE, SHOULD, NT, WAIT, STOP }, ".xx..", " we shouldn't wait." },
        { { WE, WAIT, LIKE, FOUR, STOP }, "..x..", " we wait like 4." },
        { { WE, WAIT, LIKE, AN, HOUR, STOP }, "..x...", " we wait like an hour." },
        { { WE, UH, WAIT, STOP }, ".x..", " we uh wait." },
        { { WE, LIKE, THE, BIG, HOUR, STOP }, "......", " we like the big hour." },
        // A correction: the text steps need its word to take the first of the two out.
        { { WE, WAIT, SCRATCH, THE, STOP }, "..x..", " we wait scratch the." },
        { { IN, PARIS, COMMA, WAIT, COMMA, IN, TEN, STOP }, "...x....", " in Paris, wait, in ten." },
        { { IN, PARIS, COMMA, WAIT, COMMA, WE, SHOULD, STOP }, "...x....", " in Paris we should." },
        { { WE, SHOULD, COMMA, WAIT, COMMA, IN, TEN, STOP }, "...x....", " we should in ten." },
    };
    for (size_t k = 0; k < sizeof(takes) / sizeof(takes[0]); ++k) {
        const int n = (int) strlen(takes[k].go);
        // Every take goes on with "it's.", which makes it English.
        int  ids[12];
        char want[64];
        memcpy(ids, takes[k].ids, sizeof(int) * (size_t) n);
        ids[n]     = ITS;
        ids[n + 1] = STOP;
        snprintf(want, sizeof(want), "%s it's.", takes[k].text);
        marks_say(&c, ids, n + 2);
        for (int i = 0; i < n; ++i) {
            for (int t = 0; t < 2; ++t) c.frames[i * MK_STEP + t][SAYS] = takes[k].go[i] == 'x' ? 1.0f : 0.0f;
        }
        ore_cross_out(&c.s, 1);
        MARKS_ARE(want, "a word that was not meant");
    }

    // The middle of a sentence, a taught word, another encoding, the switch, another voice.
    int line[5] = { LIKE, COMMA, ITS, WAIT, STOP };
#define FIRST_WAS_NOT_MEANT()                                               \
    do {                                                                   \
        marks_say(&c, line, 5);                                            \
        for (int t = 0; t < 2; ++t) c.frames[t][SAYS] = 1.0f;              \
    } while (0)
    FIRST_WAS_NOT_MEANT();
    ore_cross_out(&c.s, 0);
    MARKS_ARE(" it's wait.", "no new sentence");
    line[0] = LIKE_;
    FIRST_WAS_NOT_MEANT();
    c.s.dec.other_from = 0;
    c.s.dec.other_to   = 2;
    ore_cross_out(&c.s, 1);
    MARKS_ARE(" Like, it's wait.", "words from another encoding");
    c.s.dec.other_to = 0;
    const char * taught[] = { "f" };
    line[0]               = F_;
    FIRST_WAS_NOT_MEANT();
    ore_cross_out(&c.s, 1);
    MARKS_ARE(" it's wait.", "a letter that was not meant");
    CHECK(ore_session_set_vocabulary(&c.s, taught, 1) == ORE_OK, "crossing out: set vocabulary failed");
    FIRST_WAS_NOT_MEANT();
    ore_cross_out(&c.s, 1);
    MARKS_ARE(" f, it's wait.", "a taught word");
    line[0] = LIKE_;
    CHECK(ore_session_set_vocabulary(&c.s, NULL, 0) == ORE_OK, "crossing out: clear vocabulary failed");
    const char * filler[] = { "like" };
    teach(&c, filler, 1, 1);
    FIRST_WAS_NOT_MEANT();
    ore_cross_out(&c.s, 1);
    MARKS_ARE(" Like, it's wait.", "a filler that a dictionary looks for");
    CHECK(ore_session_set_taught(&c.s, NULL, 0) == ORE_OK, "crossing out: not cleared");
    ore_session_set_crossing_out(&c.s, 0);
    FIRST_WAS_NOT_MEANT();
    ore_cross_out(&c.s, 1);
    MARKS_ARE(" Like, it's wait.", "switched off");
    ore_session_set_crossing_out(&c.s, 1);
    c.m.not_meant = NULL;
    FIRST_WAS_NOT_MEANT();
    ore_cross_out(&c.s, 1);
    MARKS_ARE(" Like, it's wait.", "a voice without a row");
#undef FIRST_WAS_NOT_MEANT

    // Each row speaks the language of its lessons.
    static const struct {
        int          ids[5];
        const char * go;
        int          russian;  // which of the two rows there is
        const char * text;
    } tongues[] = {
        { { LIKE, COMMA, WE, WAIT, STOP }, "x....", 0, " like, we wait." },  // too little to call it English
        { { THE, ITS, STOP }, "xx.", 0, " the it's." },                      // nothing would be left
        { { THE, ITS, STOP }, "x..", 0, " it's." },
        { { TY, TY, STOP }, "x..", 0, " ты ты." },
        { { TY, TY, STOP }, "x..", 1, " ты." },
        { { LIKE, COMMA, TY, STOP }, "x...", 1, " like, ты." },
    };
    for (size_t k = 0; k < sizeof(tongues) / sizeof(tongues[0]); ++k) {
        const int n           = (int) strlen(tongues[k].go);
        c.m.not_meant         = tongues[k].russian ? NULL : &row;
        c.m.not_meant_russian = tongues[k].russian ? &row : NULL;
        marks_say(&c, tongues[k].ids, n);
        for (int i = 0; i < n; ++i) {
            for (int t = 0; t < 2; ++t) c.frames[i * MK_STEP + t][SAYS] = tongues[k].go[i] == 'x' ? 1.0f : 0.0f;
        }
        ore_cross_out(&c.s, 1);
        MARKS_ARE(tongues[k].text, "a word that was not meant, by language");
    }
    marks_free(&c);
}

// Question marks the model left out: one value of the frames at the end of a word says so here.
static void test_asking(void) {
    enum { WE, WE_, WAIT, THE, KIT, COMMA, STOP, ASK, BANG, YOU, YOU_, S_, F_, NAI, KNOW, SCRATCH, THAT };
    static const char * pieces[MK_NT] = {
        "\xE2\x96\x81we", "\xE2\x96\x81We", "\xE2\x96\x81wait", "\xE2\x96\x81the", "\xE2\x96\x81kit", ",",  ".",
        "?",              "!",               "\xE2\x96\x81you", "\xE2\x96\x81You", "s",                ("\xE2\x96\x81" "f"), "\xE2\x96\x81\xCE\xBD\xCE\xB1\xCE\xB9", "\xE2\x96\x81know", "\xE2\x96\x81scratch",
        "\xE2\x96\x81that",             "r4",              "r5",              "r6",              "r7",               "r8", "r9", "ra", "<blank>",
    };
    enum { SAYS = MK_J - 1 };
    static int8_t weight[MK_J];
    weight[SAYS]                   = 100;
    static const ore_word_row row = { weight, 0.01f, -0.5f, 0.0f };
    static marks_case          c;
    marks_model(&c, pieces, -1);
    c.m.asks = &row;
    // `asks` has a letter for every token: x = the voice asks in its frames.
    static const struct {
        int          ids[10];
        const char * asks;
        const char * text;
    } takes[] = {
        { { WE_, WAIT }, ".x", " We wait?" },
        { { WE_, WAIT }, "..", " We wait" },
        { { WE_, WAIT, STOP }, ".xx", " We wait?" },
        { { WE_, WAIT, STOP, YOU_, WAIT, STOP }, ".xx...", " We wait? You wait." },
        // In the place of a comma the next word opens a sentence. Without a mark nothing goes inside.
        { { WE_, WAIT, YOU, WAIT, STOP }, ".x...", " We wait you wait." },
        { { WE_, WAIT, COMMA, YOU, WAIT, STOP }, ".xx...", " We wait? You wait." },
        // A mark stands there already, or a word of two pieces.
        { { WE_, WAIT, ASK }, ".xx", " We wait?" },
        { { WE_, WAIT, BANG }, ".xx", " We wait!" },
        { { WE_, WAIT, THE, KIT, S_, STOP }, "....xx", " We wait the kits?" },
        { { WE_, WAIT, THE, KIT, S_, STOP }, "...x..", " We wait the kits." },
        // The text steps read these by their mark.
        { { WE, WAIT, COMMA, YOU, KNOW, COMMA, WE, WAIT }, "...xxx..", " we wait, you know, we wait" },
        { { WE, WAIT, YOU, KNOW }, "..xx", " we wait you know?" },
        { { WE_, WAIT, STOP, SCRATCH, THAT, STOP }, "...xxx", " We wait. scratch that." },
        // Greek has another question mark.
        { { NAI, STOP }, "xx", " \xCE\xBD\xCE\xB1\xCE\xB9." },
        // A sentence that ends with a question mark has none inside, and the next one may.
        { { WE_, WAIT, COMMA, THE, KIT, ASK }, ".xx...", " We wait, the kit?" },
        { { WE_, WAIT, COMMA, THE, KIT }, ".xx.x", " We wait, the kit?" },
        { { WE_, WAIT, STOP, YOU_, WAIT, ASK }, ".xx...", " We wait? You wait?" },
        { { WE_, WAIT, COMMA, YOU, WAIT, STOP, WE_, WAIT, ASK }, ".xx......", " We wait? You wait. We wait?" },
    };
#define ASKS(k)                                                                                       \
    do {                                                                                              \
        const int n = (int) strlen(takes[k].asks);                                                    \
        marks_say(&c, takes[k].ids, n);                                                               \
        for (int i = 0; i < n; ++i) {                                                                 \
            for (int t = 0; t < MK_STEP; ++t) c.frames[i * MK_STEP + t][SAYS] = takes[k].asks[i] == 'x' ? 1.0f : 0.0f; \
        }                                                                                             \
        ore_hear_questions(&c.s);                                                                     \
    } while (0)
    for (size_t k = 0; k < sizeof(takes) / sizeof(takes[0]); ++k) {
        ASKS(k);
        MARKS_ARE(takes[k].text, "a question");
    }
    // The word before the mark keeps its end, and the mark takes no time.
    ASKS(0);
    CHECK(c.s.dec.n_raw == 3 && c.s.dec.raw[2].step == MK_STEP + 2 && c.s.dec.raw[2].duration == 0,
          "asking: the mark stands at %d", c.s.dec.raw[c.s.dec.n_raw - 1].step);
    // The switch, words from another encoding, another voice.
    ore_session_set_marks(&c.s, 0);
    ASKS(0);
    MARKS_ARE(" We wait", "switched off");
    ore_session_set_marks(&c.s, 1);
    c.s.dec.other_from = 0;
    c.s.dec.other_to   = 2;
    ASKS(0);
    MARKS_ARE(" We wait", "words from another encoding");
    c.s.dec.other_to = 0;
    c.m.asks         = NULL;
    ASKS(0);
    MARKS_ARE(" We wait", "a voice without a row");
#undef ASKS
    marks_free(&c);
}

// The changed sounds of a second listen, and which text stays.
static void test_listening_again(void) {
    enum { NS = 16000 };
    static float tone[NS];
    for (int i = 0; i < NS; ++i) tone[i] = 0.3f * sinf(2.0f * 3.14159265f * 1000.0f * (float) i / 16000.0f);
    int     n = 0;
    float * y = ore_slower(tone, NS, &n);
    CHECK(y != NULL && n == NS * 107 / 100, "again: a second became %d samples", n);
    double worst = 0;
    for (int i = 100; y && i < n - 100; ++i) {
        const double due = 0.3 * sin(2.0 * 3.14159265358979 * 1000.0 * (double) i * 100.0 / 107.0 / 16000.0);
        if (fabs(y[i] - due) > worst) worst = fabs(y[i] - due);
    }
    CHECK(worst < 2e-3, "again: the slower tone is off by %.3g", worst);
    free(y);

    const double same[9]  = { 0 };
    const double alone[9] = { 0, 0.5, 0.5, 0.5, 0, 0, 0.5, 0, 0 };
    const int    words[3] = { 6, 6, 6 }, silent[3] = { 6, 0, 0 };
    CHECK(ore_surest((double[]) { -0.10, -0.05, -0.08 }, words, same, 3) == 1, "again: the surest text did not stay");
    CHECK(ore_surest((double[]) { -0.10, -0.10, -0.10 }, words, same, 3) == 0, "again: a tie changed the text");
    CHECK(ore_surest((double[]) { -0.05, -0.09, -0.08 }, words, alone, 3) == 2, "again: a contradicted text stayed");
    CHECK(ore_surest((double[]) { -0.05, -0.30, -0.30 }, words, alone, 3) == 0, "again: two unsure texts won");
    CHECK(ore_surest((double[]) { -0.90, 0.0, 0.0 }, silent, same, 3) == 0, "again: a text without words won");
    CHECK(ore_surest((double[]) { -0.90 }, words, same, 1) == 0, "again: one listen");
}

static void test_clip_acoustics(void) {
    const int      sr = 16000;
    const int      n  = 3 * sr;   // 3.0 s = 150 frames
    float *        x  = (float *) calloc((size_t) n, sizeof(float));
    float          env[150];
    ore_clip_stats st;
    CHECK(x != NULL, "acoustics: alloc failed");
    if (!x) return;

    // 1. Digital silence: zero voiced frames, zero dynamic range.
    ore_clip_analyze(x, n, sr, env, &st);
    CHECK(st.n_voiced == 0 && st.peak == 0.0f && st.dr_db < 1.0f,
          "acoustics: silence got voiced=%d peak=%.4f dr=%.1f", st.n_voiced, st.peak, st.dr_db);

    // 2. Steady white noise: flat envelope -> low dynamic range (< 12 dB).
    for (int i = 0; i < n; ++i) x[i] = rnd_f() * 0.05f;
    ore_clip_analyze(x, n, sr, env, &st);
    CHECK(st.dr_db < 12.0f, "acoustics: steady noise dr=%.1f dB (expected < 12)", st.dr_db);

    // 3. Two brief 5 ms clicks in quiet room noise: < 3 voiced frames & low DR.
    for (int i = 0; i < n; ++i) x[i] = rnd_f() * 0.001f;
    for (int i = 10000; i < 10080; ++i) x[i] = rnd_f() * 0.4f;
    for (int i = 30000; i < 30080; ++i) x[i] = rnd_f() * 0.4f;
    ore_clip_analyze(x, n, sr, env, &st);
    CHECK(st.dr_db < 12.0f, "acoustics: clicks dr=%.1f dB (expected < 12)", st.dr_db);

    // 4. Close-mic foreground speech (0.5s room floor + 1.0s speech + 0.2s pause + 1.0s speech + 0.3s floor).
    for (int i = 0; i < n; ++i) x[i] = rnd_f() * 0.001f;
    for (int i = 8000; i < 24000; ++i) x[i] += sinf((float) i * 0.09f) * 0.15f;
    for (int i = 27200; i < 43200; ++i) x[i] += sinf((float) i * 0.09f) * 0.15f;
    ore_clip_analyze(x, n, sr, env, &st);
    CHECK(st.dr_db >= 25.0f && st.n_voiced >= 50,
          "acoustics: foreground speech dr=%.1f dB voiced=%d", st.dr_db, st.n_voiced);

    // 5. Short steady noise preceded by a Mac-style hardware warmup hole
    //    (40 ms decaying transient + 140 ms exact zeros + 1.02 s steady noise):
    //    dead-zero warmup frames must not collapse floor to 1e-5 and fake DR >= 22 dB.
    const int n_short = (int) (1.2 * sr);  // 60 frames; nf/10 = 6 falls inside the 7 exact-zero warmup frames
    for (int i = 0; i < 640; ++i) x[i] = rnd_f() * 0.008f * (1.0f - (float) i / 640.0f);
    for (int i = 640; i < 2880; ++i) x[i] = 0.0f;
    for (int i = 2880; i < n_short; ++i) x[i] = rnd_f() * 0.025f;
    ore_clip_analyze(x, n_short, sr, env, &st);
    CHECK(st.dr_db < 12.0f,
          "acoustics: steady noise with 140ms zero warmup got dr=%.1f dB (expected < 12)", st.dr_db);

    // 7. Leading foreground speech detection:
    //    - Mac startup transient + 120 ms zero hole + quiet room before speech -> 0
    //    - Distant background talker (-10 dB) before foreground speech -> 0
    //    - Close-mic foreground speech in [160..400 ms) matching speaker level -> 1
    {
        float lenv[100];
        for (int f = 0; f < 100; ++f) lenv[f] = 0.002f;
        for (int f = 20; f < 95; ++f) lenv[f] = 0.050f;
        // 7a. Startup transient (0..40ms) + dead-zero hole (40..160ms) + quiet room (160..400ms)
        lenv[0] = 0.030f; lenv[1] = 0.015f;
        for (int f = 2; f < 8; ++f) lenv[f] = 0.0f;
        CHECK(ore_has_leading_foreground_speech(lenv, 100, 20, 0.002f, 0.050f) == 0,
              "acoustics: startup transient + quiet room wrongly triggered leading speech");
        // 7b. Background talker at -10 dB (~0.31 * rec_rms) before foreground speech
        for (int f = 0; f < 20; ++f) lenv[f] = 0.015f;
        CHECK(ore_has_leading_foreground_speech(lenv, 100, 20, 0.002f, 0.050f) == 0,
              "acoustics: -10 dB background talker wrongly triggered leading speech");
        // 7c. Dropped foreground word after Mac warmup hole matching speaker loudness
        lenv[0] = 0.015f; lenv[1] = 0.008f;
        for (int f = 2; f < 8; ++f) lenv[f] = 0.0f;
        for (int f = 8; f < 20; ++f) lenv[f] = 0.036f;
        CHECK(ore_has_leading_foreground_speech(lenv, 100, 20, 0.002f, 0.050f) == 1,
              "acoustics: dropped leading foreground word was not detected");
    }

    free(x);
}

static void test_pure_tone_and_vad_islands(void) {
    const int sr = 16000;
    const int hop = 160;
    const int n = 2 * sr;
    float * buf = (float *) calloc((size_t) n, sizeof(float));
    CHECK(buf != NULL, "tone: alloc failed");
    if (!buf) return;

    CHECK(!ore_is_isolated_click(buf, n, hop), "click: silence");
    buf[sr - 1] = 0.35f;
    buf[sr + 1] = -0.2f;
    CHECK(ore_is_isolated_click(buf, n, hop), "click: impact spanning a frame boundary");
    buf[sr + hop] = 0.002f;
    CHECK(!ore_is_isolated_click(buf, n, hop), "click: quiet activity after impact");
    for (int i = 0; i < sr / 10; ++i) buf[sr + i] = 0.12f * rnd_f();
    CHECK(!ore_is_isolated_click(buf, n, hop), "click: short speech");
    memset(buf, 0, sizeof(float) * (size_t) n);

    // 1. Digital silence is not a tone; constant sinusoid and swept chirp are.
    CHECK(ore_is_pure_tone(buf, n, hop) == 0, "tone: digital silence wrongly flagged as pure tone");
    for (int i = 0; i < n; ++i) buf[i] = 0.4f * sinf((float) (2.0 * 3.14159265358979323846 * 440.0 * i / sr));
    CHECK(ore_is_pure_tone(buf, n, hop) == 1, "tone: 440 Hz sinusoid not detected as pure tone");

    memset(buf, 0, sizeof(float) * (size_t) n);
    for (int i = 0; i < 6800; ++i) {
        const double t = (double) i / 6800.0;
        const double phase = (double) i * (2.0 * 3.14159265358979323846 * 240.0 / sr) * (1.0 + 0.4 * t);
        const double env = sin(3.14159265358979323846 * t);
        buf[2400 + i] = (float) (0.43 * sin(phase) * env * env);
    }
    CHECK(ore_is_pure_tone(buf, n, hop) == 1, "tone: swept chirp not detected as pure tone");

    // 2. Broadband speech-like mixture (multiple harmonics + noise) is not a pure tone.
    for (int i = 0; i < n; ++i) {
        buf[i] = 0.15f * sinf((float) i * 0.09f) + 0.12f * sinf((float) i * 0.27f) + 0.08f * rnd_f();
    }
    CHECK(ore_is_pure_tone(buf, n, hop) == 0, "tone: broadband signal wrongly flagged as pure tone");
    free(buf);

    // 2b. A quiet room: under the speech peak throughout and no sure voice.
    {
        float room[3200], sure[4] = { 0.4f, 0.8f, 0.9f, 0.5f };
        for (int i = 0; i < 3200; ++i) room[i] = 0.004f * rnd_f();
        CHECK(ore_is_quiet_room(room, 3200, sure, 4), "quiet room: an unsure, quiet piece writes nothing");
        sure[2] = 0.97f;
        CHECK(!ore_is_quiet_room(room, 3200, sure, 4), "quiet room: one sure frame keeps a soft voice");
        sure[2] = 0.9f;
        room[1600] = 0.03f;
        CHECK(!ore_is_quiet_room(room, 3200, sure, 4), "quiet room: a piece that reaches the speech peak is kept");
        CHECK(!ore_is_quiet_room(room, 3200, NULL, 0), "quiet room: no detector answer keeps the words");
    }

    // 3. VAD pause-island extraction: three speech blocks separated by >= 3-frame (240 ms) pauses.
    float probs[40];
    for (int i = 0; i < 40; ++i) probs[i] = 0.05f;
    for (int i = 2; i < 8; ++i) probs[i] = 0.99f;    // island 0: frames 2..8
    for (int i = 12; i < 20; ++i) probs[i] = 0.98f;  // pause 8..12 (4 frames >= 3) -> island 1: 12..20
    for (int i = 25; i < 34; ++i) probs[i] = 0.99f;  // pause 20..25 (5 frames >= 3) -> island 2: 25..34
    ore_speech_span islands[8];
    const int frame = 1280;
    const int n_isl = ore_extract_vad_islands(probs, 40, 0.5f, frame, 40 * frame, islands, 8);
    CHECK(n_isl == 3, "vad_islands: expected 3 islands, got %d", n_isl);
    if (n_isl == 3) {
        CHECK(islands[0].start == 0 && islands[0].end == 10 * frame,
              "vad_islands: island 0 bounds [%d, %d] unexpected", islands[0].start, islands[0].end);
        CHECK(islands[1].start == 10 * frame && islands[1].end == 22 * frame,
              "vad_islands: island 1 bounds [%d, %d] unexpected", islands[1].start, islands[1].end);
        CHECK(islands[2].start == 22 * frame && islands[2].end == 37 * frame,
              "vad_islands: island 2 bounds [%d, %d] unexpected", islands[2].start, islands[2].end);
        CHECK(islands[0].end <= islands[1].start && islands[1].end <= islands[2].start,
              "vad_islands: adjacent islands overlapped");
    }

    // 4. Short 2-frame (160 ms) dip bridges into one island; isolated 1-frame spike is dropped.
    for (int i = 0; i < 40; ++i) probs[i] = 0.05f;
    for (int i = 2; i < 8; ++i) probs[i] = 0.99f;
    for (int i = 10; i < 16; ++i) probs[i] = 0.99f;  // 2-frame gap (8, 9) -> bridged
    probs[30] = 0.99f;                               // 1-frame spike -> dropped
    const int n_bridged = ore_extract_vad_islands(probs, 40, 0.5f, frame, 40 * frame, islands, 8);
    CHECK(n_bridged == 1 && islands[0].active_samples == 14 * frame,
          "vad_islands: short dip / spike expected 1 island (active=%d), got %d",
          n_bridged > 0 ? islands[0].active_samples : -1, n_bridged);
}

static void test_blank_recovery_policy(void) {
    const int sr = 16000;
    ore_clip_stats close_mic = { 0.35f, 0.001f, 0.10f, 30.0f, 0.08f, 40, 250 };

    // Very short (< 3 s) clips cannot hold two >= 0.8 s speech blocks separated by a pause.
    CHECK(ore_should_split_blank_take(0, 2 * sr, sr, 3, 2, &close_mic) == 0,
          "blank_policy: 2 s multi-island clip must not split");
    CHECK(ore_should_split_blank_take(0, 3 * sr - 1, sr, 3, 2, &close_mic) == 0,
          "blank_policy: sub-3 s clip must not split");

    // Genuine multi-block repeated takes (>= 3 s, >= 2 islands, close-mic DR, quiet edge) split.
    CHECK(ore_should_split_blank_take(0, 48 * sr / 10, sr, 2, 2, &close_mic) == 1,
          "blank_policy: 4.8 s repeated speech take with quiet tail should split");
    CHECK(ore_should_split_blank_take(0, 20 * sr, sr, 1, 3, &close_mic) == 1,
          "blank_policy: 20 s close-mic multi-island take should split");

    // Recursive splits, single islands, missing quiet edges, and low DR stay silent.
    CHECK(ore_should_split_blank_take(1, 20 * sr, sr, 3, 3, &close_mic) == 0,
          "blank_policy: recursive depth must not split");
    CHECK(ore_should_split_blank_take(0, 20 * sr, sr, 3, 1, &close_mic) == 0,
          "blank_policy: single island must not split");
    CHECK(ore_should_split_blank_take(0, 20 * sr, sr, 0, 3, &close_mic) == 0,
          "blank_policy: clip with no quiet edge must not split");

    ore_clip_stats babble = close_mic;
    babble.dr_db          = 14.0f;
    CHECK(ore_should_split_blank_take(0, 20 * sr, sr, 3, 3, &babble) == 0,
          "blank_policy: low dynamic range babble must not split");

    // Isolated-crop token confidence uses geometric mean >= 0.8 (not product,
    // which drops valid 10-token fragments at 0.97 per token: 0.97^10 = 0.737).
    ore_raw_token single_hi = { .id = 1, .p = 0.85f, .step = 0, .duration = 1 };
    ore_raw_token single_lo = { .id = 1, .p = 0.79f, .step = 0, .duration = 1 };
    CHECK(ore_isolated_tokens_ok(NULL, NULL, 0) == 0, "isolated_conf: NULL/empty rejected");
    CHECK(ore_isolated_tokens_ok(NULL, &single_hi, 1) == 1, "isolated_conf: single 0.85 accepted");
    CHECK(ore_isolated_tokens_ok(NULL, &single_lo, 1) == 0, "isolated_conf: single 0.79 rejected");

    ore_raw_token ten_good[10];
    for (int i = 0; i < 10; ++i) ten_good[i] = (ore_raw_token) { .id = 1, .p = 0.97f, .step = i, .duration = 1 };
    CHECK(ore_isolated_tokens_ok(NULL, ten_good, 10) == 1,
          "isolated_conf: 10 tokens at 0.97 must pass geometric mean >= 0.8");

    ore_raw_token ten_weak_one[10];
    for (int i = 0; i < 9; ++i) ten_weak_one[i] = (ore_raw_token) { .id = 1, .p = 0.99f, .step = i, .duration = 1 };
    ten_weak_one[9] = (ore_raw_token) { .id = 1, .p = 0.10f, .step = 9, .duration = 1 };  // geom = 0.787 < 0.8
    CHECK(ore_isolated_tokens_ok(NULL, ten_weak_one, 10) == 0,
          "isolated_conf: fragment dragged below 0.8 geometric mean must reject");

    ore_raw_token bad_zero[2] = { { .id = 1, .p = 0.99f, .step = 0, .duration = 1 },
                                  { .id = 1, .p = 0.0f, .step = 1, .duration = 1 } };
    ore_raw_token bad_neg[2]  = { { .id = 1, .p = 0.99f, .step = 0, .duration = 1 },
                                  { .id = 1, .p = -0.5f, .step = 1, .duration = 1 } };
    ore_raw_token bad_nan[2]  = { { .id = 1, .p = 0.99f, .step = 0, .duration = 1 },
                                  { .id = 1, .p = NAN, .step = 1, .duration = 1 } };
    ore_raw_token bad_inf[2]  = { { .id = 1, .p = 0.99f, .step = 0, .duration = 1 },
                                  { .id = 1, .p = INFINITY, .step = 1, .duration = 1 } };
    CHECK(ore_isolated_tokens_ok(NULL, bad_zero, 2) == 0, "isolated_conf: p == 0 must reject");
    CHECK(ore_isolated_tokens_ok(NULL, bad_neg, 2) == 0, "isolated_conf: negative p must reject");
    CHECK(ore_isolated_tokens_ok(NULL, bad_nan, 2) == 0, "isolated_conf: NaN p must reject");
    CHECK(ore_isolated_tokens_ok(NULL, bad_inf, 2) == 0, "isolated_conf: Inf p must reject");
}

static void test_speaker(void) {
    // 1. FIPS 180-4 SHA-256 test vectors ("" and "abc").
    uint8_t digest[32];
    static const uint8_t want_empty[32] = {
        0xe3, 0xb0, 0xc4, 0x42, 0x98, 0xfc, 0x1c, 0x14, 0x9a, 0xfb, 0xf4, 0xc8, 0x99, 0x6f, 0xb9, 0x24,
        0x27, 0xae, 0x41, 0xe4, 0x64, 0x9b, 0x93, 0x4c, 0xa4, 0x95, 0x99, 0x1b, 0x78, 0x52, 0xb8, 0x55,
    };
    static const uint8_t want_abc[32] = {
        0xba, 0x78, 0x16, 0xbf, 0x8f, 0x01, 0xcf, 0xea, 0x41, 0x41, 0x40, 0xde, 0x5d, 0xae, 0x22, 0x23,
        0xb0, 0x03, 0x61, 0xa3, 0x96, 0x17, 0x7a, 0x9c, 0xb4, 0x10, 0xff, 0x61, 0xf2, 0x00, 0x15, 0xad,
    };
    ore_speaker_sha256((const uint8_t *) "", 0, digest);
    CHECK(memcmp(digest, want_empty, 32) == 0, "speaker: sha256('') mismatch");
    ore_speaker_sha256((const uint8_t *) "abc", 3, digest);
    CHECK(memcmp(digest, want_abc, 32) == 0, "speaker: sha256('abc') mismatch");

    // 2. Pinned digest string + corrupt / truncated weight rejection.
    CHECK(strlen(ore_speaker_expected_sha256()) == 64, "speaker: expected sha256 hex length != 64");
    CHECK(ore_speaker_validate_bytes(NULL, 0) == 0, "speaker: NULL bytes must fail validation");
    uint8_t tiny[64] = { 0 };
    CHECK(ore_speaker_validate_bytes(tiny, sizeof(tiny)) == 0, "speaker: truncated bytes must fail validation");
    const char * err = NULL;
    CHECK(ore_speaker_open_bytes(tiny, sizeof(tiny), 1, &err) == NULL && err != NULL,
          "speaker: open_bytes on truncated buffer must fail with error");

    // Full-sized all-zero buffer must fail SHA-256 verification before any parsing.
    uint8_t * bad_full = (uint8_t *) calloc(1, ORE_SPEAKER_WEIGHT_BYTES);
    CHECK(bad_full != NULL, "speaker: alloc bad_full failed");
    if (bad_full) {
        err = NULL;
        CHECK(ore_speaker_validate_bytes(bad_full, ORE_SPEAKER_WEIGHT_BYTES) == 0,
              "speaker: zero weight.bin must fail SHA-256 check");
        CHECK(ore_speaker_open_bytes(bad_full, ORE_SPEAKER_WEIGHT_BYTES, 1, &err) == NULL && err != NULL,
              "speaker: open_bytes on zero weight.bin must fail");
        free(bad_full);
    }

    // 3. SIMD conv_gemm parity across every kernel table supported on this CPU.
    const char * names[] = { "generic", "neon", "avx512", "avx512+avx2", "avx2", "sse" };
    for (size_t i = 0; i < sizeof(names) / sizeof(names[0]); ++i) {
        const ore_kernels * k = ore_kernels_named(names[i]);
        if (!k) continue;
        CHECK(ore_speaker_test_conv_gemm(k, 1) == 1, "speaker: conv_gemm failed on %s (1t)", k->name);
        CHECK(ore_speaker_test_conv_gemm(k, 4) == 1, "speaker: conv_gemm failed on %s (4t)", k->name);
    }

    // 4. Synthetic variable-length pipeline: -24 dB scale invariance, 0.000000 isolated
    //    context invariance, dense scan bounds, and 1-thread vs 4-thread bit determinism.
    CHECK(ore_speaker_test_synthetic_pipeline(1, 4) == 1,
          "speaker: synthetic variable-length pipeline / determinism test failed");

    // 5. 80 ms FDDT builder: shape, bounds, voiced/pause gating, Lock OFF zeroing,
    //    short/silent clips, and 1-thread vs 4-thread bit determinism.
    CHECK(ore_speaker_test_fddt_synthetic(1, 4) == 1,
          "speaker: synthetic FDDT builder / determinism test failed");
    CHECK(ore_speaker_build_fddt(NULL, NULL, 0, NULL, NULL, 0, NULL) == ORE_ERR_INVALID,
          "speaker: build_fddt NULL speaker must fail");
}

// ---- Target-Speaker FastConformer (enc_use_bias + FiLM + 80 ms FDDT) --------

typedef struct {
    char      name[96];
    uint32_t  n_dims;
    uint64_t  dims[4];
    uint32_t  type;  // 0 = F32, 1 = F16
    void *    data;
    size_t    bytes;
} ts_gguf_tensor;

typedef struct {
    uint8_t * data;
    size_t    len, cap;
} ts_bytebuf;

static void bb_push(ts_bytebuf * b, const void * p, size_t n) {
    if (b->len + n > b->cap) {
        size_t nc = b->cap ? b->cap * 2 : 4096;
        while (nc < b->len + n) nc *= 2;
        uint8_t * np = (uint8_t *) realloc(b->data, nc);
        if (!np) return;
        b->data = np;
        b->cap  = nc;
    }
    memcpy(b->data + b->len, p, n);
    b->len += n;
}
static void bb_u8(ts_bytebuf * b, uint8_t v) { bb_push(b, &v, 1); }
static void bb_u32(ts_bytebuf * b, uint32_t v) { bb_push(b, &v, 4); }
static void bb_i32(ts_bytebuf * b, int32_t v) { bb_push(b, &v, 4); }
static void bb_f32(ts_bytebuf * b, float v) { bb_push(b, &v, 4); }
static void bb_u64(ts_bytebuf * b, uint64_t v) { bb_push(b, &v, 8); }
static void bb_str(ts_bytebuf * b, const char * s) {
    uint64_t n = strlen(s);
    bb_u64(b, n);
    bb_push(b, s, (size_t) n);
}
static void bb_kv_str(ts_bytebuf * b, const char * k, const char * v) {
    bb_str(b, k);
    bb_u32(b, 8);
    bb_str(b, v);
}
static void bb_kv_u32(ts_bytebuf * b, const char * k, uint32_t v) {
    bb_str(b, k);
    bb_u32(b, 4);
    bb_u32(b, v);
}
static void bb_kv_i32(ts_bytebuf * b, const char * k, int32_t v) {
    bb_str(b, k);
    bb_u32(b, 5);
    bb_i32(b, v);
}
static void bb_kv_f32(ts_bytebuf * b, const char * k, float v) {
    bb_str(b, k);
    bb_u32(b, 6);
    bb_f32(b, v);
}
static void bb_kv_bool(ts_bytebuf * b, const char * k, uint8_t v) {
    bb_str(b, k);
    bb_u32(b, 7);
    bb_u8(b, v);
}

static void ts_add_tensor(ts_gguf_tensor * arr, int * count, const char * name, uint32_t type,
                          uint32_t n_dims, uint64_t d0, uint64_t d1, uint64_t d2, uint64_t d3,
                          const float * vals) {
    ts_gguf_tensor * t = &arr[(*count)++];
    memset(t, 0, sizeof(*t));
    snprintf(t->name, sizeof t->name, "%s", name);
    t->n_dims  = n_dims;
    t->dims[0] = d0;
    t->dims[1] = d1;
    t->dims[2] = d2;
    t->dims[3] = d3;
    t->type    = type;
    size_t ne  = 1;
    for (uint32_t i = 0; i < n_dims; ++i) ne *= (size_t) t->dims[i];
    t->bytes = ne * (type == 1 ? sizeof(uint16_t) : sizeof(float));
    t->data  = calloc(1, t->bytes);
    if (vals && t->data) {
        if (type == 0) {
            memcpy(t->data, vals, t->bytes);
        } else {
            uint16_t * h = (uint16_t *) t->data;
            for (size_t i = 0; i < ne; ++i) h[i] = ore_f32_to_f16(vals[i]);
        }
    }
}

typedef struct {
    int   has_pre, has_ff1, has_b0_out;
    float pre_out[64 * 16];
    float ff1_out[64 * 16];
    float b0_out[64 * 16];
    float final_out[64 * 16];
    int   T, final_T;
} ts_dump_capture;

static void ts_capture_dump(void * user, const char * name, const float * data, int rows, int cols) {
    ts_dump_capture * cap = (ts_dump_capture *) user;
    if (rows <= 0 || rows > 64 || cols != 16) return;
    if (strcmp(name, "enc.pre_encode.out") == 0) {
        memcpy(cap->pre_out, data, (size_t) rows * 16u * sizeof(float));
        cap->has_pre = 1;
        cap->T       = rows;
    } else if (strcmp(name, "enc.block.0.ff1") == 0) {
        memcpy(cap->ff1_out, data, (size_t) rows * 16u * sizeof(float));
        cap->has_ff1 = 1;
    } else if (strcmp(name, "enc.block.0.out") == 0) {
        memcpy(cap->b0_out, data, (size_t) rows * 16u * sizeof(float));
        cap->has_b0_out = 1;
    } else if (strcmp(name, "enc.final") == 0) {
        memcpy(cap->final_out, data, (size_t) rows * 16u * sizeof(float));
        cap->final_T = rows;
    }
}

// Writes a minimal valid 2-layer Parakeet TDT GGUF (d_model=16, n_heads=2, d_ff=32,
// sub_ch=4, n_mels=16, conv_kernel=3) with optional encoder biases and FiLM/FDDT.
static int write_synthetic_ts_gguf(const char * path, int use_bias, int nonzero_bias,
                                   int with_ts, const float * w1, const float * b1,
                                   const float * w2, const float * b2,
                                   const float * fw, const float * fb,
                                   int zero_l0_ff1) {
    enum { NL = 2, D = 16, NH = 2, DFF = 32, KK = 3, NMEL = 16, SC = 4, PH = 4, JH = 8, PV = 3, ND = 2, R = 4 };
    ts_gguf_tensor ts[256];
    int            nt = 0;

    float ones_d[D], ones_sc[SC];
    for (int i = 0; i < D; ++i) ones_d[i] = 1.0f;
    for (int i = 0; i < SC; ++i) ones_sc[i] = 1.0f;

    float c0w[3 * 3 * 1 * SC], pre_w[(SC * (NMEL / 8)) * D], pre_b[D];
    for (int i = 0; i < 3 * 3 * SC; ++i) c0w[i] = 0.05f * (float) ((i % 5) - 2);
    for (int i = 0; i < SC * (NMEL / 8) * D; ++i) pre_w[i] = 0.1f * (float) ((i % 7) - 3);
    for (int i = 0; i < D; ++i) pre_b[i] = 0.05f * (float) (i + 1);

    ts_add_tensor(ts, &nt, "enc.pre_encode.conv.0.weight", 0, 4, 3, 3, 1, SC, c0w);
    ts_add_tensor(ts, &nt, "enc.pre_encode.conv.0.bias", 0, 1, SC, 0, 0, 0, ones_sc);
    ts_add_tensor(ts, &nt, "enc.pre_encode.conv.2.weight", 0, 4, 3, 3, 1, SC, c0w);
    ts_add_tensor(ts, &nt, "enc.pre_encode.conv.2.bias", 0, 1, SC, 0, 0, 0, ones_sc);
    float c3w[1 * 1 * SC * SC];
    for (int i = 0; i < SC * SC; ++i) c3w[i] = (i % (SC + 1) == 0) ? 0.5f : 0.05f;
    ts_add_tensor(ts, &nt, "enc.pre_encode.conv.3.weight", 0, 4, 1, 1, SC, SC, c3w);
    ts_add_tensor(ts, &nt, "enc.pre_encode.conv.3.bias", 0, 1, SC, 0, 0, 0, NULL);
    ts_add_tensor(ts, &nt, "enc.pre_encode.conv.5.weight", 0, 4, 3, 3, 1, SC, c0w);
    ts_add_tensor(ts, &nt, "enc.pre_encode.conv.5.bias", 0, 1, SC, 0, 0, 0, ones_sc);
    ts_add_tensor(ts, &nt, "enc.pre_encode.conv.6.weight", 0, 4, 1, 1, SC, SC, c3w);
    ts_add_tensor(ts, &nt, "enc.pre_encode.conv.6.bias", 0, 1, SC, 0, 0, 0, NULL);
    ts_add_tensor(ts, &nt, "enc.pre_encode.out.weight", 0, 2, SC * (NMEL / 8), D, 0, 0, pre_w);
    ts_add_tensor(ts, &nt, "enc.pre_encode.out.bias", 0, 1, D, 0, 0, 0, pre_b);

    float w_dff[D * DFF], w_d[D * D], w_2d[D * 2 * D];
    for (int i = 0; i < D * DFF; ++i) w_dff[i] = 0.04f * (float) ((i % 7) - 3);
    for (int i = 0; i < D * D; ++i) w_d[i] = 0.05f * (float) ((i % 5) - 2);
    for (int i = 0; i < D * 2 * D; ++i) w_2d[i] = 0.03f * (float) ((i % 5) - 2);

    float b_dff[DFF], b_d[D], b_2d[2 * D];
    for (int i = 0; i < DFF; ++i) b_dff[i] = nonzero_bias ? (0.15f + 0.01f * (float) i) : 0.0f;
    for (int i = 0; i < D; ++i) b_d[i] = nonzero_bias ? (-0.10f + 0.02f * (float) i) : 0.0f;
    for (int i = 0; i < 2 * D; ++i) b_2d[i] = nonzero_bias ? (0.05f - 0.005f * (float) i) : 0.0f;

    for (int l = 0; l < NL; ++l) {
        char n[96];
#define BN(s) (snprintf(n, sizeof n, "enc.blocks.%d." s, l), n)
        const float * l1w = (l == 0 && zero_l0_ff1) ? NULL : w_dff;
        ts_add_tensor(ts, &nt, BN("norm_ff1.weight"), 0, 1, D, 0, 0, 0, ones_d);
        ts_add_tensor(ts, &nt, BN("norm_ff1.bias"), 0, 1, D, 0, 0, 0, NULL);
        ts_add_tensor(ts, &nt, BN("ff1.linear1.weight"), 0, 2, D, DFF, 0, 0, l1w);
        ts_add_tensor(ts, &nt, BN("ff1.linear2.weight"), 0, 2, DFF, D, 0, 0, l1w);
        ts_add_tensor(ts, &nt, BN("norm_attn.weight"), 0, 1, D, 0, 0, 0, ones_d);
        ts_add_tensor(ts, &nt, BN("norm_attn.bias"), 0, 1, D, 0, 0, 0, NULL);
        ts_add_tensor(ts, &nt, BN("attn.linear_q.weight"), 0, 2, D, D, 0, 0, w_d);
        ts_add_tensor(ts, &nt, BN("attn.linear_k.weight"), 0, 2, D, D, 0, 0, w_d);
        ts_add_tensor(ts, &nt, BN("attn.linear_v.weight"), 0, 2, D, D, 0, 0, w_d);
        ts_add_tensor(ts, &nt, BN("attn.linear_out.weight"), 0, 2, D, D, 0, 0, w_d);
        ts_add_tensor(ts, &nt, BN("attn.linear_pos.weight"), 0, 2, D, D, 0, 0, w_d);
        ts_add_tensor(ts, &nt, BN("attn.pos_bias_u"), 0, 2, D / NH, NH, 0, 0, NULL);
        ts_add_tensor(ts, &nt, BN("attn.pos_bias_v"), 0, 2, D / NH, NH, 0, 0, NULL);
        ts_add_tensor(ts, &nt, BN("norm_conv.weight"), 0, 1, D, 0, 0, 0, ones_d);
        ts_add_tensor(ts, &nt, BN("norm_conv.bias"), 0, 1, D, 0, 0, 0, NULL);
        ts_add_tensor(ts, &nt, BN("conv.pointwise1.weight"), 0, 3, 1, D, 2 * D, 0, w_2d);
        ts_add_tensor(ts, &nt, BN("conv.pointwise2.weight"), 0, 3, 1, D, D, 0, w_d);
        ts_add_tensor(ts, &nt, BN("conv.depthwise.weight"), 0, 3, KK, 1, D, 0, NULL);
        ts_add_tensor(ts, &nt, BN("conv.bn.weight"), 0, 1, D, 0, 0, 0, ones_d);
        ts_add_tensor(ts, &nt, BN("conv.bn.bias"), 0, 1, D, 0, 0, 0, NULL);
        ts_add_tensor(ts, &nt, BN("conv.bn.running_mean"), 0, 1, D, 0, 0, 0, NULL);
        ts_add_tensor(ts, &nt, BN("conv.bn.running_var"), 0, 1, D, 0, 0, 0, ones_d);
        ts_add_tensor(ts, &nt, BN("norm_ff2.weight"), 0, 1, D, 0, 0, 0, ones_d);
        ts_add_tensor(ts, &nt, BN("norm_ff2.bias"), 0, 1, D, 0, 0, 0, NULL);
        ts_add_tensor(ts, &nt, BN("ff2.linear1.weight"), 0, 2, D, DFF, 0, 0, w_dff);
        ts_add_tensor(ts, &nt, BN("ff2.linear2.weight"), 0, 2, DFF, D, 0, 0, w_dff);
        ts_add_tensor(ts, &nt, BN("norm_out.weight"), 0, 1, D, 0, 0, 0, ones_d);
        ts_add_tensor(ts, &nt, BN("norm_out.bias"), 0, 1, D, 0, 0, 0, NULL);
        if (use_bias) {
            // Mix F16 and F32 biases, and omit `attn.linear_pos.bias` to test absent=zero.
            ts_add_tensor(ts, &nt, BN("ff1.linear1.bias"), 1, 1, DFF, 0, 0, 0, (l == 0 && zero_l0_ff1) ? NULL : b_dff);
            ts_add_tensor(ts, &nt, BN("ff1.linear2.bias"), 0, 1, D, 0, 0, 0, (l == 0 && zero_l0_ff1) ? NULL : b_d);
            ts_add_tensor(ts, &nt, BN("attn.linear_q.bias"), 0, 1, D, 0, 0, 0, b_d);
            ts_add_tensor(ts, &nt, BN("attn.linear_k.bias"), 1, 1, D, 0, 0, 0, b_d);
            ts_add_tensor(ts, &nt, BN("attn.linear_v.bias"), 0, 1, D, 0, 0, 0, b_d);
            ts_add_tensor(ts, &nt, BN("attn.linear_out.bias"), 0, 1, D, 0, 0, 0, b_d);
            ts_add_tensor(ts, &nt, BN("conv.pointwise1.bias"), 1, 1, 2 * D, 0, 0, 0, b_2d);
            ts_add_tensor(ts, &nt, BN("conv.pointwise2.bias"), 0, 1, D, 0, 0, 0, b_d);
            ts_add_tensor(ts, &nt, BN("ff2.linear1.bias"), 0, 1, DFF, 0, 0, 0, b_dff);
            ts_add_tensor(ts, &nt, BN("ff2.linear2.bias"), 1, 1, D, 0, 0, 0, b_d);
        }
#undef BN
        if (with_ts) {
#define TN(s) (snprintf(n, sizeof n, "enc.layers.%d." s, l), n)
            // Layer 0: FiLM (F16) + FDDT (F32); Layer 1: FiLM (F32) only (tests partial-layer FDDT).
            const uint32_t ft = (l == 0) ? 1u : 0u;
            ts_add_tensor(ts, &nt, TN("spk_film.w1"), ft, 2, 256, R, 0, 0, w1);
            ts_add_tensor(ts, &nt, TN("spk_film.b1"), ft, 1, R, 0, 0, 0, b1);
            ts_add_tensor(ts, &nt, TN("spk_film.w2"), ft, 2, R, 2 * D, 0, 0, w2);
            ts_add_tensor(ts, &nt, TN("spk_film.b2"), ft, 1, 2 * D, 0, 0, 0, b2);
            if (l == 0) {
                ts_add_tensor(ts, &nt, TN("spk_fddt.w"), 0, 2, 4, 2 * D, 0, 0, fw);
                ts_add_tensor(ts, &nt, TN("spk_fddt.b"), 0, 1, 2 * D, 0, 0, 0, fb);
            }
#undef TN
        }
    }

    // Emit "a" with duration 0 at the start and after "b", then "b" with duration 1.
    // Two symbols per frame exercise greedy replay without triggering the six-symbol beam retry.
    const float embed[PV * PH] = { [0] = 1.0f, [PH] = -1.0f };
    const float wx[4 * PH * PH] = { [2 * PH * PH] = 1.0f };  // First cell reads the embedding sign.
    ts_add_tensor(ts, &nt, "pred.embed.weight", 0, 2, PH, PV, 0, 0, embed);
    ts_add_tensor(ts, &nt, "pred.lstm.0.Wx", 0, 2, PH, 4 * PH, 0, 0, wx);
    ts_add_tensor(ts, &nt, "pred.lstm.0.Wh", 0, 2, PH, 4 * PH, 0, 0, NULL);
    ts_add_tensor(ts, &nt, "pred.lstm.0.bias", 0, 1, 4 * PH, 0, 0, 0, NULL);
    // Pass through the first JH channels so speaker conditioning is visible at the joint.
    float enc_w[JH * D] = { 0 };
    for (int j = 0; j < JH; ++j) enc_w[j * D + j] = 1.0f;
    ts_add_tensor(ts, &nt, "joint.enc.weight", 0, 2, D, JH, 0, 0, enc_w);
    ts_add_tensor(ts, &nt, "joint.enc.bias", 0, 1, JH, 0, 0, 0, NULL);
    // Each normalized encoder channel is bounded by sqrt(D) = 4. Only the positive
    // predictor output after "a" lifts the scores for "b" and duration 1 above 4.
    const float pred_w[JH * PH] = { [0] = 64.0f, [PH] = 64.0f };
    const float out_w[(PV + ND) * JH] = { [JH] = 1.0f, [(PV + 1) * JH + 1] = 1.0f };
    const float out_b[PV + ND] = { [0] = 4.0f, [PV] = 4.0f };
    ts_add_tensor(ts, &nt, "joint.pred.weight", 0, 2, PH, JH, 0, 0, pred_w);
    ts_add_tensor(ts, &nt, "joint.pred.bias", 0, 1, JH, 0, 0, 0, NULL);
    ts_add_tensor(ts, &nt, "joint.out.weight", 0, 2, JH, PV + ND, 0, 0, out_w);
    ts_add_tensor(ts, &nt, "joint.out.bias", 0, 1, PV + ND, 0, 0, 0, out_b);

    // Serialize GGUF v3.
    ts_bytebuf kv = { 0 };
    uint64_t   n_kv = 0;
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
    if (use_bias) { bb_kv_u32(&kv, "parakeet.encoder.use_bias", 1); ++n_kv; }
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
    bb_u32(&kv, 9); bb_u32(&kv, 8); bb_u64(&kv, PV); bb_str(&kv, "a"); bb_str(&kv, "b"); bb_str(&kv, "<blk>"); ++n_kv;
    // The blank ID controls decoding. The vocabulary also needs its control type.
    bb_str(&kv, "tokenizer.ggml.token_type");
    bb_u32(&kv, 9); bb_u32(&kv, 4); bb_u64(&kv, PV); bb_u32(&kv, 1); bb_u32(&kv, 1); bb_u32(&kv, 3); ++n_kv;
    if (with_ts) {
        bb_kv_u32(&kv, "openramble.ts.has_film", 1); ++n_kv;
        bb_kv_u32(&kv, "openramble.ts.film_dim", 256); ++n_kv;
        bb_kv_u32(&kv, "openramble.ts.film_rank", R); ++n_kv;
        bb_kv_u32(&kv, "openramble.ts.has_fddt", 1); ++n_kv;
        bb_kv_u32(&kv, "openramble.ts.fddt_dim", 4); ++n_kv;
    }

    ts_bytebuf out = { 0 };
    bb_push(&out, "GGUF", 4);
    bb_u32(&out, 3);
    bb_u64(&out, (uint64_t) nt);
    bb_u64(&out, n_kv);
    bb_push(&out, kv.data, kv.len);
    free(kv.data);

    uint64_t data_off = 0;
    for (int i = 0; i < nt; ++i) {
        bb_str(&out, ts[i].name);
        bb_u32(&out, ts[i].n_dims);
        for (uint32_t d = 0; d < ts[i].n_dims; ++d) bb_u64(&out, ts[i].dims[d]);
        bb_u32(&out, ts[i].type);
        bb_u64(&out, data_off);
        data_off = (data_off + ts[i].bytes + 31u) & ~(uint64_t) 31u;
    }
    while (out.len & 31u) bb_u8(&out, 0);
    for (int i = 0; i < nt; ++i) {
        bb_push(&out, ts[i].data, ts[i].bytes);
        while (out.len & 31u) bb_u8(&out, 0);
        free(ts[i].data);
    }

    int ok = write_file(path, out.data, out.len);
    free(out.data);
    return ok;
}

static void test_ts_fastconformer(const char * scratch) {
    extern ore_session * ore_session_open_kernels(const ore_model * model, int threads, const char * kernels);
    enum { D = 16, R = 4, NS = 16000 };
    float * clip = (float *) malloc((size_t) NS * sizeof(float));
    CHECK(clip != NULL, "ts: clip alloc failed");
    if (!clip) return;
    for (int i = 0; i < NS; ++i) {
        float t = (float) i / 16000.0f;
        clip[i] = 0.25f * sinf(2.0f * 3.14159265f * 260.0f * t) + 0.10f * sinf(2.0f * 3.14159265f * 780.0f * t);
    }

    // 1. Legacy GGUF (use_bias=0, no TS weights) baseline encode.
    const char * err = NULL;
    CHECK(write_synthetic_ts_gguf(scratch, 0, 0, 0, NULL, NULL, NULL, NULL, NULL, NULL, 0), "ts: write legacy gguf");
    ore_model * m_leg = ore_model_open(scratch, &err);
    CHECK(m_leg != NULL, "ts: open legacy gguf failed (%s)", err ? err : "");
    float enc_legacy[64 * D];
    int   T_leg = 0;
    if (m_leg) {
        CHECK(ore_model_has_speaker_cond(NULL) == 0 && ore_model_has_speaker_cond(m_leg) == 0,
              "ts: legacy model must report ore_model_has_speaker_cond == 0");
        CHECK(ore_speaker_use_post_filter(NULL, 0) == 0 && ore_speaker_use_post_filter(NULL, 1) == 0 &&
                  ore_speaker_use_post_filter(m_leg, 0) == 0 && ore_speaker_use_post_filter(m_leg, 1) == 1,
              "ts: ore_speaker_use_post_filter mismatch for NULL/legacy model");
        CHECK(m_leg->enc_use_bias == 0 && m_leg->ts_has_film == 0 && m_leg->ts_has_fddt == 0,
              "ts: legacy flags unexpectedly set");
        ore_session * s = ore_session_open_kernels(m_leg, 1, "generic");
        const float * enc = NULL;
        CHECK(s != NULL && ore_encode(s, clip, NS, &enc, &T_leg) && T_leg > 0 && T_leg <= 64,
              "ts: legacy encode failed");
        if (enc && T_leg > 0) memcpy(enc_legacy, enc, (size_t) T_leg * D * sizeof(float));
        ore_session_close(s);

        // A prepared session gives the same numbers and has nothing left to build.
        s = ore_session_open_kernels(m_leg, 1, "generic");
        ore_session_prepare(s);
        ore_session_prepare(NULL);
        const uint16_t * table = s ? s->pos_proj : NULL;
        int              T     = 0;
        CHECK(table != NULL && ore_encode(s, clip, NS, &enc, &T) && T == T_leg &&
                  memcmp(enc, enc_legacy, (size_t) T * D * sizeof(float)) == 0,
              "prepare: a prepared session encodes differently");
        const int longest = s ? s->pos_proj_cap : 0;
        ore_session_prepare(s);
        CHECK(s && s->pos_proj == table && s->pos_proj_cap == longest && longest >= 192,
              "prepare: the table was built again");
        ore_session_close(s);
        ore_model_close(m_leg);
    }

    // 2. enc_use_bias=1 with all-zero biases must match legacy bit-for-bit;
    //    enc_use_bias=1 with non-zero F16/F32 biases must measurably alter encoder output.
    CHECK(write_synthetic_ts_gguf(scratch, 1, 0, 0, NULL, NULL, NULL, NULL, NULL, NULL, 0), "ts: write zero-bias gguf");
    ore_model * m_zb = ore_model_open(scratch, &err);
    CHECK(m_zb != NULL && m_zb->enc_use_bias == 1, "ts: open zero-bias gguf failed (%s)", err ? err : "");
    if (m_zb) {
        ore_session * s = ore_session_open_kernels(m_zb, 1, "generic");
        const float * enc = NULL;
        int           T   = 0;
        CHECK(s != NULL && ore_encode(s, clip, NS, &enc, &T) && T == T_leg, "ts: zero-bias encode failed");
        if (enc && T == T_leg) {
            CHECK(memcmp(enc, enc_legacy, (size_t) T * D * sizeof(float)) == 0,
                  "ts: enc_use_bias=1 with zero biases diverged from legacy");
        }
        ore_session_close(s);
        ore_model_close(m_zb);
    }

    CHECK(write_synthetic_ts_gguf(scratch, 1, 1, 0, NULL, NULL, NULL, NULL, NULL, NULL, 0), "ts: write bias gguf");
    ore_model * m_nb = ore_model_open(scratch, &err);
    CHECK(m_nb != NULL && m_nb->enc_use_bias == 1, "ts: open bias gguf failed (%s)", err ? err : "");
    if (m_nb) {
        CHECK(m_nb->blocks[0].ff1_l1_b != NULL && m_nb->blocks[0].att_pos_b == NULL,
              "ts: optional bias presence mismatch");
        ore_session * s = ore_session_open_kernels(m_nb, 1, "generic");
        const float * enc = NULL;
        int           T   = 0;
        CHECK(s != NULL && ore_encode(s, clip, NS, &enc, &T) && T == T_leg, "ts: bias encode failed");
        if (enc && T == T_leg) {
            float max_diff = 0.0f;
            for (int i = 0; i < T * D; ++i) {
                float df = fabsf(enc[i] - enc_legacy[i]);
                if (df > max_diff) max_diff = df;
            }
            CHECK(max_diff > 1e-3f, "ts: non-zero encoder biases had no effect (max_diff=%.6f)", (double) max_diff);
        }
        ore_session_close(s);
        ore_model_close(m_nb);
    }

    // 3. Dual FiLM + 80 ms FDDT: exact math verification + has_owner==0 bit-exact identity.
    float w1[R * 256], b1[R], w2[2 * D * R], b2[2 * D], fw[2 * D * 4], fb[2 * D];
    for (int i = 0; i < R * 256; ++i) w1[i] = 0.05f * sinf((float) (i + 1) * 0.13f);
    for (int i = 0; i < R; ++i) b1[i] = 0.1f * (float) (i - 1);
    for (int i = 0; i < 2 * D * R; ++i) w2[i] = 0.15f * cosf((float) (i + 1) * 0.21f);
    for (int i = 0; i < 2 * D; ++i) b2[i] = 0.05f * (float) ((i % 5) - 2);
    for (int i = 0; i < 2 * D * 4; ++i) fw[i] = 0.2f * sinf((float) (i + 1) * 0.37f);
    for (int i = 0; i < 2 * D; ++i) fb[i] = -0.04f + 0.01f * (float) (i % 7);

    // 3a. With non-zero weights (same backbone as legacy), verify has_owner==0 is bit-identical to legacy.
    CHECK(write_synthetic_ts_gguf(scratch, 0, 0, 1, w1, b1, w2, b2, fw, fb, 0), "ts: write ts-cond gguf");
    ore_model * m_ts = ore_model_open(scratch, &err);
    CHECK(m_ts != NULL && m_ts->ts_has_film == 1 && m_ts->ts_has_fddt == 1 &&
              m_ts->blocks[0].has_spk_film == 1 && m_ts->blocks[0].has_spk_fddt == 1 &&
              m_ts->blocks[1].has_spk_film == 1 && m_ts->blocks[1].has_spk_fddt == 0,
          "ts: open ts-cond gguf metadata/layers mismatch (%s)", err ? err : "");
    if (m_ts) {
        CHECK(ore_model_has_speaker_cond(m_ts) == 1,
              "ts: TS-FastConformer model must report ore_model_has_speaker_cond == 1");
        CHECK(ore_speaker_use_post_filter(m_ts, 0) == 0 && ore_speaker_use_post_filter(m_ts, 1) == 0,
              "ts: TS-FastConformer model must skip post-hoc filter when Voice Lock is off or on");
        ore_session * s = ore_session_open_kernels(m_ts, 2, "generic");
        const float * enc = NULL;
        int           T   = 0;
        CHECK(s != NULL && ore_encode(s, clip, NS, &enc, &T) && T == T_leg, "ts: unconditioned encode failed");
        if (enc && T == T_leg) {
            CHECK(memcmp(enc, enc_legacy, (size_t) T * D * sizeof(float)) == 0,
                  "ts: has_owner==0 initial run diverged from legacy");
        }
        // Invalid speaker-cond args rejected without crashing.
        float emb_bad[256] = { 0 };
        emb_bad[0] = NAN;
        CHECK(ore_session_set_speaker_cond(NULL, emb_bad, NULL, 0) == (int) ORE_ERR_INVALID, "ts: NULL session");
        CHECK(ore_session_set_speaker_cond(s, emb_bad, NULL, 0) == (int) ORE_ERR_INVALID, "ts: NaN emb");
        float emb_zero[256] = { 0 };
        CHECK(ore_session_set_speaker_cond(s, emb_zero, NULL, 0) == (int) ORE_OK && s->has_owner == 0,
              "ts: all-zero emb must set has_owner=0");
        float emb_ok[256];
        for (int i = 0; i < 256; ++i) emb_ok[i] = sinf((float) (i + 1) * 0.17f);
        CHECK(ore_session_set_speaker_cond(s, emb_ok, NULL, 5) == (int) ORE_ERR_INVALID, "ts: T>0 NULL fddt");
        CHECK(ore_session_set_speaker_cond(s, emb_ok, NULL, -1) == (int) ORE_ERR_INVALID, "ts: T<0");
        // Set active owner, run, then clear with NULL -> must return bit-exact legacy output!
        CHECK(ore_session_set_speaker_cond(s, emb_ok, NULL, 0) == (int) ORE_OK && s->has_owner == 1,
              "ts: set FiLM-only owner failed");
        ore_session_trim(s);
        CHECK(s->has_owner == 1, "ts: ore_session_trim must preserve owner conditioning");
        CHECK(ore_encode(s, clip, NS, &enc, &T) && T == T_leg, "ts: FiLM-only encode failed");
        CHECK(memcmp(enc, enc_legacy, (size_t) T * D * sizeof(float)) != 0,
              "ts: active FiLM conditioning did not change encoder output");
        CHECK(ore_session_set_speaker_cond(s, NULL, NULL, 0) == (int) ORE_OK && s->has_owner == 0,
              "ts: clear speaker cond failed");
        CHECK(ore_encode(s, clip, NS, &enc, &T) && T == T_leg &&
                  memcmp(enc, enc_legacy, (size_t) T * D * sizeof(float)) == 0,
              "ts: clearing owner conditioning did not restore bit-exact legacy output");
        ore_session_close(s);
        ore_model_close(m_ts);
    }

    // 3b. Exact mathematical reference check on layer 0 (ff1 weights zeroed so
    //     enc.block.0.ff1 == x_in * (1 + tanh(gamma_g) + tanh(gamma_f[t])) + (beta_g + beta_f[t]),
    //     including edge-frame clamping with T_fddt = T - 2!).
    CHECK(write_synthetic_ts_gguf(scratch, 0, 0, 1, w1, b1, w2, b2, fw, fb, 1), "ts: write ref-check gguf");
    ore_model * m_ref = ore_model_open(scratch, &err);
    CHECK(m_ref != NULL, "ts: open ref-check gguf failed (%s)", err ? err : "");
    if (m_ref) {
        ore_session * s = ore_session_open_kernels(m_ref, 2, "generic");
        ts_dump_capture cap;
        memset(&cap, 0, sizeof cap);
        s->dump      = ts_capture_dump;
        s->dump_user = &cap;

        float emb_raw[256], emb_norm[256];
        double n2 = 0.0;
        for (int i = 0; i < 256; ++i) {
            emb_raw[i] = cosf((float) (i + 1) * 0.09f);
            n2 += (double) emb_raw[i] * (double) emb_raw[i];
        }
        float inv = (float) (1.0 / sqrt(n2));
        for (int i = 0; i < 256; ++i) emb_norm[i] = emb_raw[i] * inv;

        // Deliberately pass T_fddt = 11 (< T = 13) to test min(t, T_fddt - 1) clamping.
        enum { T_FDDT = 11 };
        float fddt[T_FDDT * 4];
        for (int t = 0; t < T_FDDT; ++t) {
            fddt[t * 4 + 0] = -0.5f + 0.1f * (float) t;
            fddt[t * 4 + 1] = 0.6f - 0.08f * (float) t;
            fddt[t * 4 + 2] = -0.3f + 0.05f * (float) t;
            // Whose part a step lies in is for the engine: the weights know 0 and 1.
            fddt[t * 4 + 3] = (t % 3 == 0) ? 0.0f : (t % 3 == 1 ? 1.0f : ORE_SPEAKER_OWNER_PART);
        }
        CHECK(ore_session_set_speaker_cond(s, emb_raw, fddt, T_FDDT) == (int) ORE_OK, "ts: set emb+fddt failed");
        const float * enc = NULL;
        int           T   = 0;
        CHECK(ore_encode(s, clip, NS, &enc, &T) && cap.has_pre && cap.has_ff1 && T == 13,
              "ts: ref-check encode failed (T=%d)", T);

        // Compute textbook reference using quantized F16 w1/b1/w2/b2 (matching GGUF layer 0 F16 storage).
        float h_ref[R], gg_ref[D], bg_ref[D];
        for (int r = 0; r < R; ++r) {
            float acc = ore_f16_to_f32(ore_f32_to_f16(b1[r]));
            for (int k = 0; k < 256; ++k) {
                acc += ore_f16_to_f32(ore_f32_to_f16(w1[r * 256 + k])) * emb_norm[k];
            }
            h_ref[r] = acc / (1.0f + expf(-acc));
        }
        for (int c = 0; c < D; ++c) {
            float gacc = ore_f16_to_f32(ore_f32_to_f16(b2[c]));
            float bacc = ore_f16_to_f32(ore_f32_to_f16(b2[D + c]));
            for (int r = 0; r < R; ++r) {
                gacc += ore_f16_to_f32(ore_f32_to_f16(w2[c * R + r])) * h_ref[r];
                bacc += ore_f16_to_f32(ore_f32_to_f16(w2[(D + c) * R + r])) * h_ref[r];
            }
            gg_ref[c] = tanhf(gacc);
            bg_ref[c] = bacc;
        }
        float max_err = 0.0f;
        for (int t = 0; t < T; ++t) {
            const int     ft = t < T_FDDT ? t : (T_FDDT - 1);
            const float   f[4] = { fddt[ft * 4], fddt[ft * 4 + 1], fddt[ft * 4 + 2], fddt[ft * 4 + 3] > 0.0f };
            for (int c = 0; c < D; ++c) {
                float gf = tanhf(fw[c * 4 + 0] * f[0] + fw[c * 4 + 1] * f[1] +
                                 fw[c * 4 + 2] * f[2] + fw[c * 4 + 3] * f[3] + fb[c]);
                float bf = fw[(D + c) * 4 + 0] * f[0] + fw[(D + c) * 4 + 1] * f[1] +
                           fw[(D + c) * 4 + 2] * f[2] + fw[(D + c) * 4 + 3] * f[3] + fb[D + c];
                float want = cap.pre_out[t * D + c] * (1.0f + gg_ref[c] + gf) + (bg_ref[c] + bf);
                float got  = cap.ff1_out[t * D + c];
                float errv = fabsf(got - want);
                if (errv > max_err) max_err = errv;
            }
        }
        CHECK(max_err < 1e-4f, "ts: FiLM+FDDT layer 0 mismatch vs textbook reference (max_err=%.6g)", (double) max_err);
        ore_session_close(s);
        ore_model_close(m_ref);
    }

    // Damaged model metadata (d_ff=0, joint_hidden=0, dither=NaN, f_min==f_max) must be refused on open.
    {
        FILE * fp = fopen(scratch, "rb");
        if (fp) {
            fseek(fp, 0, SEEK_END);
            const long fsz = ftell(fp);
            fseek(fp, 0, SEEK_SET);
            uint8_t * raw = fsz > 0 ? (uint8_t *) malloc((size_t) fsz) : NULL;
            if (raw && fread(raw, 1, (size_t) fsz, fp) == (size_t) fsz) {
                const char * keys[4] = {
                    "stt.parakeet.encoder.d_ff",
                    "stt.parakeet.joint.hidden",
                    "stt.frontend.dither",
                    "stt.frontend.f_min",
                };
                uint32_t bad_u32[4] = { 0u, 0u, 0x7FC00000u, 0x45FA0000u };  // 0, 0, NaN, 8000.0f
                for (int ki = 0; ki < 4; ++ki) {
                    const size_t klen = strlen(keys[ki]);
                    size_t       pos  = 0;
                    for (size_t p = 0; p + klen + 8 <= (size_t) fsz; ++p) {
                        if (memcmp(raw + p, keys[ki], klen) == 0) { pos = p + klen + 4; break; }
                    }
                    CHECK(pos > 0, "model_meta: key %s not found in synthetic GGUF", keys[ki]);
                    if (pos > 0) {
                        uint8_t saved[4];
                        memcpy(saved, raw + pos, 4);
                        memcpy(raw + pos, &bad_u32[ki], 4);
                        const char * oerr = NULL;
                        ore_model *  bm   = ore_model_open_memory(raw, (size_t) fsz, &oerr);
                        CHECK(bm == NULL, "model_meta: invalid %s must not open", keys[ki]);
                        if (bm) ore_model_close(bm);
                        memcpy(raw + pos, saved, 4);
                    }
                }
            }
            free(raw);
            fclose(fp);
        }
    }

    remove(scratch);
    free(clip);
}

static void test_speaker_parity_and_longform_fixes(const char * scratch) {
    extern ore_session * ore_session_open_kernels(const ore_model * model, int threads, const char * kernels);
    extern void          ore_session_set_dump(ore_session * s, ore_dump_fn fn, void * user);

    // --- Bug #7 & #10: Speaker min samples (3200), weighted scan pooling, robust voiced_thresh ---
    const int spk_fail = ore_speaker_test_v52_fixes();
    CHECK(spk_fail == 0,
          "part2_speaker: v52 speaker checks failed (bitmask=0x%x: bit1=bug7, bit2=bug10a_weighted, bit3=bug10b_clink, bit4=bug10c_flat_music)",
          spk_fail);

    // --- Bug #6: recover_isolated() must propagate exact fddt_frame_offset ---
    {
        enum { D = 16, R = 4, NS = 24 * 1280 };
        float w1[R * 256], b1[R], w2[2 * D * R], b2[2 * D], fw[2 * D * 4], fb[2 * D];
        memset(w1, 0, sizeof w1);
        memset(b1, 0, sizeof b1);
        memset(w2, 0, sizeof w2);
        memset(b2, 0, sizeof b2);
        memset(fw, 0, sizeof fw);
        memset(fb, 0, sizeof fb);
        // FDDT directly adds +0.5 * f[0] (sim_short) to beta on every channel so
        // frame offset errors show up cleanly in enc.block.0.ff1!
        for (int c = 0; c < D; ++c) fw[(D + c) * 4 + 0] = 0.5f;
        CHECK(write_synthetic_ts_gguf(scratch, 0, 0, 1, w1, b1, w2, b2, fw, fb, 1),
              "part2_bug6: write_synthetic_ts_gguf failed");
        const char * err = NULL;
        ore_model *  m   = ore_model_open(scratch, &err);
        CHECK(m != NULL, "part2_bug6: open model failed (%s)", err ? err : "");
        if (m) {
            ore_session * s = ore_session_open_kernels(m, 1, "generic");
            CHECK(s != NULL, "part2_bug6: open session failed");
            if (s) {
                float * clip = (float *) calloc(NS, sizeof(float));
                for (int i = 0; i < NS; ++i) clip[i] = 0.15f * sinf(0.07f * (float) i) + 0.08f * cosf(0.19f * (float) i);
                float emb[256];
                memset(emb, 0, sizeof emb);
                emb[0] = 1.0f;
                // Frames 0..4 = leading silence (sim_short = 0.0); frames 5..23 = owner (sim_short = 0.90).
                float fddt[24 * 4];
                memset(fddt, 0, sizeof fddt);
                for (int t = 5; t < 24; ++t) {
                    fddt[t * 4 + 0] = 0.90f;
                    fddt[t * 4 + 1] = 0.85f;
                    fddt[t * 4 + 2] = 0.20f;
                    fddt[t * 4 + 3] = 1.0f;
                }
                CHECK(ore_session_set_speaker_cond(s, emb, fddt, 24) == (int) ORE_OK,
                      "part2_bug6: set speaker cond failed");

                ts_dump_capture cap;
                memset(&cap, 0, sizeof cap);
                ore_session_set_dump(s, ts_capture_dump, &cap);
                ore_speech_span span = { 5 * 1280, 13 * 1280, 8 * 1280 };
                CHECK(ore_recover_isolated(s, clip, span, 0.0, -1.0) == ORE_OK,
                      "part2_bug6: recover_isolated returned error");
                CHECK(cap.has_pre && cap.has_ff1 && cap.T >= 4, "part2_bug6: dump missing");
                if (cap.has_pre && cap.has_ff1 && cap.T >= 4) {
                    // Frame 0 of the cropped span corresponds to clip frame 5 (sim_short=0.90 -> beta=+0.45).
                    // Without the fix, recover_isolated indexes fddt[0] (sim_short=0.0 -> beta=0.0, err=0.45!).
                    float max_err = 0.0f;
                    for (int c = 0; c < D; ++c) {
                        const float want = cap.pre_out[0 * D + c] + 0.5f * 0.90f;
                        const float errv = fabsf(cap.ff1_out[0 * D + c] - want);
                        if (errv > max_err) max_err = errv;
                    }
                    CHECK(max_err < 1e-3f,
                          "part2_bug6: recover_isolated ignored span.start fddt_frame_offset (max_err=%.4f, want <1e-3)",
                          (double) max_err);
                }
                // A stretch without words in the owner's part is read once more on its
                // own, with its own rows, whose voiced steps then count as his. A part
                // that is not his, or does not sound like him, stays silent.
                for (int is_his = 1; is_his >= -1; --is_his) {
                    for (int t = 0; t < 24; ++t) {
                        fddt[t * 4 + 0] = 0.30f;
                        fddt[t * 4 + 1] = is_his < 0 ? 0.30f : 0.60f;
                        fddt[t * 4 + 3] = t < 5 ? 0.0f : (is_his ? ORE_SPEAKER_OWNER_PART : 1.0f);
                    }
                    CHECK(ore_session_set_speaker_cond(s, emb, fddt, 24) == (int) ORE_OK, "owner's gaps: rows failed");
                    const float * whole = NULL;
                    int           steps = 0;
                    CHECK(ore_encode(s, clip, NS, &whole, &steps) && ore_decode(s, whole, steps, ORE_SCAN_NONE),
                          "owner's gaps: cannot prepare the take");
                    memset(&cap, 0, sizeof cap);
                    s->dec.n_raw = 0;
                    CHECK(ore_read_owner_gaps(s, clip, NS, 24, 0.0) == ORE_OK, "owner's gaps: failed");
                    CHECK(cap.has_ff1 == (is_his > 0), "owner's gaps: case %d was %sread again", is_his,
                          cap.has_ff1 ? "" : "not ");
                    if (cap.has_pre && cap.has_ff1 && cap.T > 8) {
                        const float quiet = cap.ff1_out[0] - cap.pre_out[0], his = cap.ff1_out[8 * D] - cap.pre_out[8 * D];
                        CHECK(fabsf(quiet - 0.5f * 0.30f) < 1e-3f && fabsf(his - 0.5f * 0.75f) < 1e-3f,
                              "owner's gaps: steps count as %.3f and %.3f, not 0.30 and 0.75", 2.0 * quiet, 2.0 * his);
                    }
                    CHECK(s->owner_floor == 0.0f && s->fddt_frame_offset == 0, "owner's gaps: the session kept traces");
                }
                // A failed island split must leave the entire piece available
                // for the next onset scan. Only the first island is long enough.
                ore_session_set_dump(s, NULL, NULL);
                ore_session_set_speaker_cond(s, NULL, NULL, 0);
                float * take = (float *) calloc(2 * NS, sizeof(float));
                for (int i = 0; i < 2 * NS; ++i) take[i] = 0.0001f;
                memcpy(take + 6400, clip, NS * sizeof(float));
                const float * enc = NULL;
                int frames = 0;
                CHECK(ore_encode(s, take, 2 * NS, &enc, &frames) && ore_decode(s, enc, frames, ORE_SCAN_NONE),
                      "cannot prepare full take");
                CHECK(ore_session_joint_frames(s) == frames && ore_session_joint_frame_ms(s) == 80.0,
                      "a frame should cover 80 ms, not %.3f", ore_session_joint_frame_ms(s));
                s->dec.last_stretch = 1.07;
                CHECK(fabs(ore_session_joint_frame_ms(s) - 80.0 / 1.07) < 1e-9, "a slowed listen has shorter frames");
                s->dec.last_stretch = 0.0;
                if (s->dec.last_proj && frames > 0) {
                    const size_t bytes = (size_t) frames * m->joint_hidden * sizeof(float);
                    float * original = malloc(bytes);
                    memcpy(original, s->dec.last_proj, bytes);
                    ore_speech_span cuts[] = { { 6400, 25600, 19200 }, { 32000, 38400, 6400 } };
                    CHECK(ore_recover_blank(s, take, 2 * NS, 0, -1, 0, 3, cuts, 2) == ORE_OK, "split failed");
                    CHECK(s->dec.last_T == frames && s->dec.last_proj &&
                              !memcmp(s->dec.last_proj, original, bytes),
                          "a rejected split left the last fragment on the full recording clock");
                    // So must a tail that was heard twice and kept: the marks need its frames.
                    int accepted = 1;
                    free(s->dec.raw);
                    s->dec.raw    = (ore_raw_token *) calloc(1, sizeof(ore_raw_token));
                    s->dec.raw[0] = (ore_raw_token) { .id = 1, .p = 0.5f };
                    s->dec.n_raw = s->dec.cap_raw = 1;
                    CHECK(ore_retry_tail(s, take, 2 * NS, frames, &accepted) == ORE_OK && !accepted, "tail retry failed");
                    CHECK(s->dec.n_raw == 1 && s->dec.raw[0].id == 1 && s->dec.last_T == frames && s->dec.last_proj &&
                              !memcmp(s->dec.last_proj, original, bytes),
                          "a rejected tail retry left other words or another recording's frames");
                    free(original);
                }
                free(take);

                // Nearby owner speech outside the gap does not license a retry.
                CHECK(ore_owner_supports_gap(s, 20, 120), "no profile in open dictation");
                float f[120 * 4] = { 0 };
                for (int i = 0; i < 120; ++i) {
                    f[4 * i]     = i < 30 || i >= 110 ? 0.9f : 0.1f;
                    f[4 * i + 3] = 1;
                }
                ore_session_set_speaker_cond(s, emb, f, 120);
                CHECK(!ore_owner_supports_gap(s, 20, 120), "border words must not count");
                CHECK(!ore_owner_supports_gap(s, 40, 140), "incomplete profile must not count");
                for (int i = 40; i < 60; ++i) f[4 * i + 1] = 0.5f;
                ore_session_set_speaker_cond(s, emb, f, 120);
                CHECK(ore_owner_supports_gap(s, 20, 120), "voiced owner within the gap");
                f[4 * 40 + 3] = 0;
                ore_session_set_speaker_cond(s, emb, f, 120);
                CHECK(!ore_owner_supports_gap(s, 20, 120), "unvoiced similarity must not count");
                ore_session_close(s);
                free(clip);
            }
            ore_model_close(m);
        }
        remove(scratch);
    }

    // --- Bug #8 & Bug #11: Synthetic VAD model for Lock-ON recovery gating & longform overlap ---
    {
        enum { NMELS = 16, SUBCH = 4, D = 8, DFF = 16, VH = 4, VK = 3 };
        struct ore_model m;
        memset(&m, 0, sizeof m);
        m.d_model        = D;
        m.d_ff           = DFF;
        m.n_mels         = NMELS;
        m.sub_ch         = SUBCH;
        m.length_masking = 1;
        CHECK(ore_mel_init(&m.mel, 16000, 512, 400, 160, NMELS, 0.0f, 8000.0f, 0.97f), "part2_vad: mel init failed");

        const size_t n_flat = (size_t) SUBCH * (NMELS / 8);
        float * z_c0w = (float *) calloc((size_t) SUBCH * 9, sizeof(float));
        float * z_c0b = (float *) calloc((size_t) SUBCH, sizeof(float));
        float * z_c2t = (float *) calloc((size_t) 9 * SUBCH, sizeof(float));
        float * z_c2b = (float *) calloc((size_t) SUBCH, sizeof(float));
        float * z_c3w = (float *) calloc((size_t) SUBCH * SUBCH, sizeof(float));
        float * z_c3b = (float *) calloc((size_t) SUBCH, sizeof(float));
        float * z_c5t = (float *) calloc((size_t) 9 * SUBCH, sizeof(float));
        float * z_c5b = (float *) calloc((size_t) SUBCH, sizeof(float));
        float * z_c6w = (float *) calloc((size_t) SUBCH * SUBCH, sizeof(float));
        float * z_c6b = (float *) calloc((size_t) SUBCH, sizeof(float));
        float * z_pow = (float *) calloc((size_t) D * n_flat, sizeof(float));
        float * z_pob = (float *) calloc((size_t) D, sizeof(float));
        float * z_vpw = (float *) calloc((size_t) VH * D, sizeof(float));
        float * z_vpb = (float *) calloc((size_t) VH, sizeof(float));
        float * z_vcw = (float *) calloc((size_t) VH * VH * VK, sizeof(float));
        float * z_vcb = (float *) calloc((size_t) VH, sizeof(float));
        float * z_vow = (float *) calloc((size_t) VH, sizeof(float));
        for (int i = 0; i < VH; ++i) {
            z_vcb[i] = 2.0f;
            z_vow[i] = 1.0f;
        }
        m.c0w.type = ORE_T_F32; m.c0w.data = (const uint8_t *) z_c0w;
        m.c0b.type = ORE_T_F32; m.c0b.data = (const uint8_t *) z_c0b;
        m.c2_t     = z_c2t;
        m.c2b.type = ORE_T_F32; m.c2b.data = (const uint8_t *) z_c2b;
        m.c3w.type = ORE_T_F32; m.c3w.data = (const uint8_t *) z_c3w;
        m.c3b.type = ORE_T_F32; m.c3b.data = (const uint8_t *) z_c3b;
        m.c5_t     = z_c5t;
        m.c5b.type = ORE_T_F32; m.c5b.data = (const uint8_t *) z_c5b;
        m.c6w.type = ORE_T_F32; m.c6w.data = (const uint8_t *) z_c6w;
        m.c6b.type = ORE_T_F32; m.c6b.data = (const uint8_t *) z_c6b;
        m.pre_out_w.type = ORE_T_F32; m.pre_out_w.data = (const uint8_t *) z_pow;
        m.pre_out_b.type = ORE_T_F32; m.pre_out_b.data = (const uint8_t *) z_pob;
        // High VAD probability (~0.999) everywhere to simulate dense bystander / loud music.
        m.has_vad        = 1;
        m.vad_hidden     = VH;
        m.vad_kernel     = VK;
        m.vad_proj_w     = z_vpw;
        m.vad_proj_b     = z_vpb;
        m.vad_ctx_w      = z_vcw;
        m.vad_ctx_b      = z_vcb;
        m.vad_out_w      = z_vow;
        m.vad_out_b      = 2.0f;
        m.vad_threshold  = 0.5f;
        m.vad_min_speech = 0.25;
        m.vad_min_gap    = 0.1;
        m.seg_max        = 30.0;
        m.seg_min        = 12.0;
        m.seg_min_pause  = 0.24;
        m.seg_scan_block = 60.0;

        ore_session * s = ore_session_open_kernels(&m, 1, "generic");
        CHECK(s != NULL, "part2_vad: session open failed");
        if (s) {
            // --- Bug #8: Lock-ON recovery_speech must reject bystander-only FDDT ---
            const int sr   = 16000;
            const int n_4s = 4 * sr;
            float *   clip = (float *) calloc((size_t) n_4s, sizeof(float));
            for (int i = 0; i < n_4s; ++i) clip[i] = 0.2f * sinf(0.05f * (float) i) + 0.1f * cosf(0.17f * (float) i);

            float emb[256];
            memset(emb, 0, sizeof emb);
            emb[0] = 1.0f;
            float fddt_bystander[50 * 4];
            float fddt_owner[50 * 4];
            for (int t = 0; t < 50; ++t) {
                fddt_bystander[t * 4 + 0] = -0.05f;
                fddt_bystander[t * 4 + 1] = 0.02f;
                fddt_bystander[t * 4 + 2] = 0.10f;
                fddt_bystander[t * 4 + 3] = 1.0f;

                fddt_owner[t * 4 + 0] = 0.55f;
                fddt_owner[t * 4 + 1] = 0.50f;
                fddt_owner[t * 4 + 2] = 0.10f;
                fddt_owner[t * 4 + 3] = 1.0f;
            }
            ore_speech_span iso = { 0 }, isl[8];
            int             n_isl = 0;
            CHECK(ore_session_set_speaker_cond(s, emb, fddt_bystander, 50) == (int) ORE_OK,
                  "part2_bug8: set bystander cond failed");
            const int lv_byst = ore_recovery_speech(s, clip, n_4s, &iso, isl, &n_isl);
            CHECK(lv_byst == 0 && n_isl == 0,
                  "part2_bug8: Lock-ON recovery_speech resurrected bystander (lv=%d, islands=%d; want 0, 0)",
                  lv_byst, n_isl);

            CHECK(ore_session_set_speaker_cond(s, emb, fddt_owner, 50) == (int) ORE_OK,
                  "part2_bug8: set owner cond failed");
            const int lv_own = ore_recovery_speech(s, clip, n_4s, &iso, isl, &n_isl);
            CHECK(lv_own > 0, "part2_bug8: Lock-ON recovery_speech wrongly blocked owner (lv=%d)", lv_own);
            CHECK(ore_session_set_speaker_cond(s, NULL, NULL, 0) == (int) ORE_OK, "part2_bug8: clear cond failed");
            free(clip);

            // --- Bug #11a: 38.4 s continuous high-VAD loud music must valley-cut in [18, 28]s + 2.0 s overlap ---
            const int n_long = 384 * (sr / 10);  /* 38.4 s */
            float *   long_p = (float *) calloc((size_t) n_long, sizeof(float));
            for (int i = 0; i < n_long; ++i) {
                const double sec = (double) i / (double) sr;
                // Distinct acoustic dip (valley) at [22.0 s, 23.0 s] inside continuous high-VAD music.
                const float amp = (sec >= 22.0 && sec <= 23.0) ? 0.02f : 0.25f;
                long_p[i]       = amp * sinf(0.05f * (float) i);
            }
            ore_segment * segs  = NULL;
            int           n_seg = 0;
            CHECK(ore_segments(s, long_p, n_long, &segs, &n_seg) && n_seg == 2,
                  "part2_bug11a: expected 2 segments for 38.4 s continuous clip, got %d", n_seg);
            if (segs && n_seg == 2) {
                const int64_t end0    = segs[0].start + segs[0].n_samples;
                const int64_t overlap = end0 - segs[1].start;
                const double  mid_cut = (double) (segs[1].start + end0) / (2.0 * (double) sr);
                CHECK(mid_cut >= 21.5 && mid_cut <= 23.5,
                      "part2_bug11a: expected valley cut near 22.5 s (in [18,28]s), got %.2f s", mid_cut);
                CHECK(overlap == (int64_t) (2 * sr),
                      "part2_bug11a: expected 2.0 s (%d samples) overlap, got %lld samples", 2 * sr,
                      (long long) overlap);
                CHECK(segs[0].n_samples <= 30 * sr && segs[1].n_samples <= 30 * sr,
                      "part2_bug11a: segment exceeded 30 s limit (%lld, %lld)",
                      (long long) segs[0].n_samples, (long long) segs[1].n_samples);
            }
            free(segs);
            free(long_p);

            // A cut near the model limit after a forced split leaves too
            // little room for a second of left context. Force long windows
            // so this exercises the same cap without depending on VAD noise.
            m.seg_min = 29.75;
            const int dense_len = 64 * sr;
            float *   dense     = (float *) calloc((size_t) dense_len, sizeof(float));
            segs = NULL;
            CHECK(ore_segments(s, dense, dense_len, &segs, &n_seg) && n_seg >= 3,
                  "dense speech: expected at least two boundaries");
            int64_t covered = 0;
            for (int i = 0; i < n_seg; ++i) {
                const ore_segment part = segs[i];
                CHECK(part.core_start == covered && part.start <= part.core_start &&
                          part.start + part.n_samples >= part.core_end && part.n_samples <= 30 * sr,
                      "dense speech: segment %d missed %lld owned samples", i,
                      (long long) (part.core_end - part.start - part.n_samples));
                covered = part.core_end;
            }
            CHECK(covered == dense_len, "dense speech: missing ending");
            free(segs);
            free(dense);
            m.seg_min = 12.0;

            // --- Bug #11b: Overlap-and-merge word-timestamp stitching & boundary dedup ---
            {
                const char * pieces[4] = { "\xE2\x96\x81hello", "\xE2\x96\x81world", ("\xE2\x96\x81" "again"), "<blk>" };
                uint32_t     plen[4];
                uint8_t      ptype[4] = { 1, 1, 1, 3 };
                for (int i = 0; i < 4; ++i) plen[i] = (uint32_t) strlen(pieces[i]);
                m.vocab.n_tokens  = 4;
                m.vocab.piece     = pieces;
                m.vocab.piece_len = plen;
                m.vocab.type      = ptype;
                m.vocab.unk_id    = -1;

                // Piece 0 covers [0..23500 ms), owns [0..22500 ms).
                // Words: "hello" at 21000..21320 (mid 21160 < 22500 -> KEEP),
                //        "world" at 22320..22560 (mid 22440 < 22500 -> KEEP),
                //        "again" at 22800..23120 (mid 22960 >= 22500 -> DROP).
                ore_raw_token raw0[3] = {
                    { 0, 0.99f, 262, 4, 0.0f },  // ~20960..21280
                    { 1, 0.99f, 279, 3, 0.0f },  // ~22320..22560 (mid 22440)
                    { 2, 0.99f, 285, 4, 0.0f },  // ~22800..23120 (mid 22960)
                };
                s->dec.raw   = raw0;
                s->dec.n_raw = 3;
                CHECK(ore_append_window_for_test(s, 0.0, 23500.0, -1.0, 22500.0, 0), "part2_bug11b: piece0 append");

                // Piece 1 covers [21500..38400 ms), owns [22500..38400 ms).
                // Suppose "world" jittered +80 ms to 22460..22700 (mid 22580 >= 22500!):
                // boundary dedup must recognize it matches previous "world" and drop it,
                // while keeping "again" cleanly -> exact transcript "hello world again"!
                ore_raw_token raw1[3] = {
                    { 0, 0.99f, 0, 4, 0.0f },   // 21500..21820 (mid 21660 < 22500 -> DROP)
                    { 1, 0.99f, 12, 3, 0.0f },  // 22460..22700 (mid 22580 -> DEDUP!)
                    { 2, 0.99f, 17, 4, 0.0f },  // 22860..23180 (mid 23020 -> KEEP)
                };
                s->dec.raw   = raw1;
                s->dec.n_raw = 3;
                CHECK(ore_append_window_for_test(s, 21500.0, 38400.0, 22500.0, -1.0, 1),
                      "part2_bug11b: piece1 append");
                s->dec.raw   = NULL;
                s->dec.n_raw = 0;

                CHECK(strcmp(ore_text(s), "hello world again") == 0 && ore_word_count(s) == 3,
                      "part2_bug11b: overlap stitching mismatch: got '%s' (%d words)", ore_text(s), ore_word_count(s));
            }
            // Damaged segmenter bounds (seg_max=1.0, seg_min=-5.0) must never yield a negative cut.
            {
                const double saved_max = m.seg_max, saved_min = m.seg_min;
                m.seg_max = 1.0;
                m.seg_min = -5.0;
                const int64_t short_len = 3 * 16000;
                float *       tone      = (float *) calloc((size_t) short_len, sizeof(float));
                for (int64_t i = 0; i < short_len; ++i) tone[i] = 0.2f * sinf(0.1f * (float) i);
                ore_segment * segs = NULL;
                int           nsegs = 0;
                CHECK(ore_segments(s, tone, short_len, &segs, &nsegs) == 1 && nsegs >= 1,
                      "vad_bounds: negative seg_min must not loop or underflow");
                free(segs);
                free(tone);
                m.seg_max = saved_max;
                m.seg_min = saved_min;
            }
            ore_session_close(s);
        }

        // Damaged GGUF files with non-finite or out-of-range VAD segmenter metadata must be refused on open.
        {
            const float cases[6][3] = {
                { 30.0f, 2.0f, 60.0f },  // valid baseline
                { NAN,   2.0f, 60.0f },
                { 30.0f, 2.0f, INFINITY },
                { 30.0f, 2.0f, 1e30f },
                { 1.0f, -5.0f, 60.0f },
                { 30.0f, 0.0f, 60.0f },
            };
            for (int bc = 0; bc < 6; ++bc) {
                enum { B_D = 16, B_DFF = 16, B_NH = 2, B_KK = 3, B_SC = 4, B_NMEL = 16, B_PH = 8, B_JH = 8, B_PV = 3, B_ND = 2, B_VH = 4, B_VK = 3 };
                ts_gguf_tensor ts[64];
                int            nt = 0;
                ts_add_tensor(ts, &nt, "enc.pre_encode.conv.0.weight", 0, 4, 3, 3, 1, B_SC, NULL);
                ts_add_tensor(ts, &nt, "enc.pre_encode.conv.0.bias", 0, 1, B_SC, 0, 0, 0, NULL);
                ts_add_tensor(ts, &nt, "enc.pre_encode.conv.2.weight", 0, 4, 3, 3, 1, B_SC, NULL);
                ts_add_tensor(ts, &nt, "enc.pre_encode.conv.2.bias", 0, 1, B_SC, 0, 0, 0, NULL);
                ts_add_tensor(ts, &nt, "enc.pre_encode.conv.3.weight", 0, 4, 1, 1, B_SC, B_SC, NULL);
                ts_add_tensor(ts, &nt, "enc.pre_encode.conv.3.bias", 0, 1, B_SC, 0, 0, 0, NULL);
                ts_add_tensor(ts, &nt, "enc.pre_encode.conv.5.weight", 0, 4, 3, 3, 1, B_SC, NULL);
                ts_add_tensor(ts, &nt, "enc.pre_encode.conv.5.bias", 0, 1, B_SC, 0, 0, 0, NULL);
                ts_add_tensor(ts, &nt, "enc.pre_encode.conv.6.weight", 0, 4, 1, 1, B_SC, B_SC, NULL);
                ts_add_tensor(ts, &nt, "enc.pre_encode.conv.6.bias", 0, 1, B_SC, 0, 0, 0, NULL);
                ts_add_tensor(ts, &nt, "enc.pre_encode.out.weight", 0, 2, (uint64_t) B_SC * (B_NMEL / 8), B_D, 0, 0, NULL);
                ts_add_tensor(ts, &nt, "enc.pre_encode.out.bias", 0, 1, B_D, 0, 0, 0, NULL);
                ts_add_tensor(ts, &nt, "enc.blocks.0.norm_ff1.weight", 0, 1, B_D, 0, 0, 0, NULL);
                ts_add_tensor(ts, &nt, "enc.blocks.0.norm_ff1.bias", 0, 1, B_D, 0, 0, 0, NULL);
                ts_add_tensor(ts, &nt, "enc.blocks.0.ff1.linear1.weight", 0, 2, B_D, B_DFF, 0, 0, NULL);
                ts_add_tensor(ts, &nt, "enc.blocks.0.ff1.linear2.weight", 0, 2, B_DFF, B_D, 0, 0, NULL);
                ts_add_tensor(ts, &nt, "enc.blocks.0.norm_attn.weight", 0, 1, B_D, 0, 0, 0, NULL);
                ts_add_tensor(ts, &nt, "enc.blocks.0.norm_attn.bias", 0, 1, B_D, 0, 0, 0, NULL);
                ts_add_tensor(ts, &nt, "enc.blocks.0.attn.linear_q.weight", 0, 2, B_D, B_D, 0, 0, NULL);
                ts_add_tensor(ts, &nt, "enc.blocks.0.attn.linear_k.weight", 0, 2, B_D, B_D, 0, 0, NULL);
                ts_add_tensor(ts, &nt, "enc.blocks.0.attn.linear_v.weight", 0, 2, B_D, B_D, 0, 0, NULL);
                ts_add_tensor(ts, &nt, "enc.blocks.0.attn.linear_out.weight", 0, 2, B_D, B_D, 0, 0, NULL);
                ts_add_tensor(ts, &nt, "enc.blocks.0.attn.linear_pos.weight", 0, 2, B_D, B_D, 0, 0, NULL);
                ts_add_tensor(ts, &nt, "enc.blocks.0.attn.pos_bias_u", 0, 2, B_D / B_NH, B_NH, 0, 0, NULL);
                ts_add_tensor(ts, &nt, "enc.blocks.0.attn.pos_bias_v", 0, 2, B_D / B_NH, B_NH, 0, 0, NULL);
                ts_add_tensor(ts, &nt, "enc.blocks.0.norm_conv.weight", 0, 1, B_D, 0, 0, 0, NULL);
                ts_add_tensor(ts, &nt, "enc.blocks.0.norm_conv.bias", 0, 1, B_D, 0, 0, 0, NULL);
                ts_add_tensor(ts, &nt, "enc.blocks.0.conv.pointwise1.weight", 0, 3, 1, B_D, 2 * B_D, 0, NULL);
                ts_add_tensor(ts, &nt, "enc.blocks.0.conv.depthwise.weight", 0, 3, B_KK, 1, B_D, 0, NULL);
                ts_add_tensor(ts, &nt, "enc.blocks.0.conv.bn.weight", 0, 1, B_D, 0, 0, 0, NULL);
                ts_add_tensor(ts, &nt, "enc.blocks.0.conv.bn.bias", 0, 1, B_D, 0, 0, 0, NULL);
                ts_add_tensor(ts, &nt, "enc.blocks.0.conv.bn.running_mean", 0, 1, B_D, 0, 0, 0, NULL);
                float ones[B_D]; for (int i = 0; i < B_D; ++i) ones[i] = 1.0f;
                ts_add_tensor(ts, &nt, "enc.blocks.0.conv.bn.running_var", 0, 1, B_D, 0, 0, 0, ones);
                ts_add_tensor(ts, &nt, "enc.blocks.0.conv.pointwise2.weight", 0, 3, 1, B_D, B_D, 0, NULL);
                ts_add_tensor(ts, &nt, "enc.blocks.0.norm_ff2.weight", 0, 1, B_D, 0, 0, 0, NULL);
                ts_add_tensor(ts, &nt, "enc.blocks.0.norm_ff2.bias", 0, 1, B_D, 0, 0, 0, NULL);
                ts_add_tensor(ts, &nt, "enc.blocks.0.ff2.linear1.weight", 0, 2, B_D, B_DFF, 0, 0, NULL);
                ts_add_tensor(ts, &nt, "enc.blocks.0.ff2.linear2.weight", 0, 2, B_DFF, B_D, 0, 0, NULL);
                ts_add_tensor(ts, &nt, "enc.blocks.0.norm_out.weight", 0, 1, B_D, 0, 0, 0, NULL);
                ts_add_tensor(ts, &nt, "enc.blocks.0.norm_out.bias", 0, 1, B_D, 0, 0, 0, NULL);
                ts_add_tensor(ts, &nt, "pred.embed.weight", 0, 2, B_PH, B_PV, 0, 0, NULL);
                ts_add_tensor(ts, &nt, "pred.lstm.0.Wx", 0, 2, B_PH, 4 * B_PH, 0, 0, NULL);
                ts_add_tensor(ts, &nt, "pred.lstm.0.Wh", 0, 2, B_PH, 4 * B_PH, 0, 0, NULL);
                ts_add_tensor(ts, &nt, "pred.lstm.0.bias", 0, 1, 4 * B_PH, 0, 0, 0, NULL);
                ts_add_tensor(ts, &nt, "joint.enc.weight", 0, 2, B_D, B_JH, 0, 0, NULL);
                ts_add_tensor(ts, &nt, "joint.enc.bias", 0, 1, B_JH, 0, 0, 0, NULL);
                ts_add_tensor(ts, &nt, "joint.pred.weight", 0, 2, B_PH, B_JH, 0, 0, NULL);
                ts_add_tensor(ts, &nt, "joint.pred.bias", 0, 1, B_JH, 0, 0, 0, NULL);
                ts_add_tensor(ts, &nt, "joint.out.weight", 0, 2, B_JH, B_PV + B_ND, 0, 0, NULL);
                ts_add_tensor(ts, &nt, "joint.out.bias", 0, 1, B_PV + B_ND, 0, 0, 0, NULL);
                ts_add_tensor(ts, &nt, "vad.proj.weight", 0, 3, 1, B_D, B_VH, 0, NULL);
                ts_add_tensor(ts, &nt, "vad.proj.bias", 0, 1, B_VH, 0, 0, 0, NULL);
                ts_add_tensor(ts, &nt, "vad.ctx.weight", 0, 3, B_VK, B_VH, B_VH, 0, NULL);
                ts_add_tensor(ts, &nt, "vad.ctx.bias", 0, 1, B_VH, 0, 0, 0, NULL);
                ts_add_tensor(ts, &nt, "vad.out.weight", 0, 1, B_VH, 0, 0, 0, NULL);
                ts_add_tensor(ts, &nt, "vad.out.bias", 0, 1, 1, 0, 0, 0, NULL);

                ts_bytebuf kv = { 0 };
                uint64_t   nk = 0;
                bb_kv_str(&kv, "general.architecture", "parakeet"); ++nk;
                bb_kv_str(&kv, "stt.parakeet.head_kind", "tdt"); ++nk;
                bb_kv_str(&kv, "stt.parakeet.encoder.att_context_style", "regular"); ++nk;
                bb_kv_str(&kv, "stt.parakeet.encoder.conv_norm_type", "batch_norm"); ++nk;
                bb_kv_str(&kv, "stt.parakeet.joint.activation", "relu"); ++nk;
                bb_kv_str(&kv, "stt.frontend.type", "mel"); ++nk;
                bb_kv_str(&kv, "stt.frontend.window", "hann"); ++nk;
                bb_kv_str(&kv, "stt.frontend.normalize", "per_feature"); ++nk;
                bb_kv_u32(&kv, "stt.parakeet.encoder.n_layers", 1); ++nk;
                bb_kv_u32(&kv, "stt.parakeet.encoder.d_model", B_D); ++nk;
                bb_kv_u32(&kv, "stt.parakeet.encoder.n_heads", B_NH); ++nk;
                bb_kv_u32(&kv, "stt.parakeet.encoder.d_ff", B_DFF); ++nk;
                bb_kv_u32(&kv, "stt.parakeet.encoder.conv_kernel", B_KK); ++nk;
                bb_kv_u32(&kv, "stt.parakeet.encoder.subsampling_factor", 8); ++nk;
                bb_kv_u32(&kv, "stt.parakeet.encoder.subsampling_channels", B_SC); ++nk;
                bb_kv_bool(&kv, "stt.parakeet.encoder.xscaling", 0); ++nk;
                bb_kv_i32(&kv, "stt.parakeet.encoder.att_context_left", -1); ++nk;
                bb_kv_i32(&kv, "stt.parakeet.encoder.att_context_right", -1); ++nk;
                bb_kv_u32(&kv, "stt.parakeet.predictor.hidden", B_PH); ++nk;
                bb_kv_u32(&kv, "stt.parakeet.predictor.n_layers", 1); ++nk;
                bb_kv_u32(&kv, "stt.parakeet.predictor.vocab", B_PV); ++nk;
                bb_kv_u32(&kv, "stt.parakeet.joint.hidden", B_JH); ++nk;
                bb_kv_u32(&kv, "stt.parakeet.joint.num_extra_outputs", B_ND); ++nk;
                bb_kv_u32(&kv, "tokenizer.ggml.blank_token_id", B_PV - 1); ++nk;
                bb_kv_u32(&kv, "stt.frontend.num_mels", B_NMEL); ++nk;
                bb_kv_u32(&kv, "stt.frontend.sample_rate", 16000); ++nk;
                bb_kv_u32(&kv, "stt.frontend.n_fft", 512); ++nk;
                bb_kv_u32(&kv, "stt.frontend.win_length", 400); ++nk;
                bb_kv_u32(&kv, "stt.frontend.hop_length", 160); ++nk;
                bb_kv_f32(&kv, "stt.frontend.f_min", 0.0f); ++nk;
                bb_kv_f32(&kv, "stt.frontend.f_max", 8000.0f); ++nk;
                bb_kv_f32(&kv, "stt.frontend.pre_emphasis", 0.97f); ++nk;
                bb_kv_f32(&kv, "stt.frontend.dither", 0.0f); ++nk;
                bb_str(&kv, "stt.parakeet.tdt.durations");
                bb_u32(&kv, 9); bb_u32(&kv, 4); bb_u64(&kv, B_ND); bb_u32(&kv, 0); bb_u32(&kv, 1); ++nk;
                bb_str(&kv, "tokenizer.ggml.tokens");
                bb_u32(&kv, 9); bb_u32(&kv, 8); bb_u64(&kv, B_PV); bb_str(&kv, "a"); bb_str(&kv, "b"); bb_str(&kv, "<blk>"); ++nk;
                bb_kv_u32(&kv, "stt.parakeet.vad.hidden", B_VH); ++nk;
                bb_kv_u32(&kv, "stt.parakeet.vad.context_kernel", B_VK); ++nk;
                bb_kv_str(&kv, "stt.parakeet.vad.activation", "silu"); ++nk;
                bb_kv_f32(&kv, "stt.parakeet.vad.speech_threshold", 0.5f); ++nk;
                bb_kv_f32(&kv, "stt.parakeet.vad.min_speech_seconds", 0.1f); ++nk;
                bb_kv_f32(&kv, "stt.parakeet.vad.min_gap_seconds", 0.1f); ++nk;
                bb_kv_f32(&kv, "stt.parakeet.segmenter.max_segment_seconds", cases[bc][0]); ++nk;
                bb_kv_f32(&kv, "stt.parakeet.segmenter.min_segment_seconds", cases[bc][1]); ++nk;
                bb_kv_f32(&kv, "stt.parakeet.segmenter.min_pause_seconds", 0.2f); ++nk;
                bb_kv_f32(&kv, "stt.parakeet.segmenter.scan_block_seconds", cases[bc][2]); ++nk;

                ts_bytebuf gbuf = { 0 };
                bb_push(&gbuf, "GGUF", 4); bb_u32(&gbuf, 3); bb_u64(&gbuf, (uint64_t) nt); bb_u64(&gbuf, nk);
                bb_push(&gbuf, kv.data, kv.len); free(kv.data);
                uint64_t off = 0;
                for (int i = 0; i < nt; ++i) {
                    bb_str(&gbuf, ts[i].name); bb_u32(&gbuf, ts[i].n_dims);
                    for (uint32_t d = 0; d < ts[i].n_dims; ++d) bb_u64(&gbuf, ts[i].dims[d]);
                    bb_u32(&gbuf, ts[i].type); bb_u64(&gbuf, off);
                    off = (off + ts[i].bytes + 31u) & ~(uint64_t) 31u;
                }
                while (gbuf.len & 31u) bb_u8(&gbuf, 0);
                for (int i = 0; i < nt; ++i) {
                    bb_push(&gbuf, ts[i].data, ts[i].bytes);
                    while (gbuf.len & 31u) bb_u8(&gbuf, 0);
                    free(ts[i].data);
                }
                const char * oerr = NULL;
                ore_model *  bm   = ore_model_open_memory(gbuf.data, gbuf.len, &oerr);
                if (bc == 0) {
                    CHECK(bm != NULL, "vad_bounds: valid baseline VAD GGUF must open (err=%s)", oerr ? oerr : "none");
                } else {
                    CHECK(bm == NULL, "vad_bounds: case %d with invalid segmenter metadata must not open", bc);
                }
                if (bm) ore_model_close(bm);
                free(gbuf.data);
            }
        }

        ore_mel_free(&m.mel);
        free(z_c0w); free(z_c0b); free(z_c2t); free(z_c2b);
        free(z_c3w); free(z_c3b); free(z_c5t); free(z_c5b);
        free(z_c6w); free(z_c6b); free(z_pow); free(z_pob);
        free(z_vpw); free(z_vpb); free(z_vcw); free(z_vcb); free(z_vow);
    }
}

static void lm_wr16(uint8_t * p, uint16_t v) { memcpy(p, &v, 2); }
static void lm_wr32(uint8_t * p, uint32_t v) { memcpy(p, &v, 4); }

static void test_bpe_lm_and_alsd_fusion(const char * scratch_path) {
    // 1. Build a valid minimal `.orlm` v1 binary in memory (vocab=6, ext=8, BOS=6, EOS=7):
    //    Bigrams:  (0, 1) lp=-0.20, bow=-0.30, trigrams: (0,1,2) lp=-0.35
    //              (1, 2) lp=-0.50, bow=-0.20, trigrams: none
    //              (6, 0) lp=-0.15, bow=-0.10, trigrams: (6,0,1) lp=-0.25
    //    Unigrams: w=0..7 with distinct lp and bow.
    enum { V = 6, EV = 8, N1 = 8, N2 = 3, N3 = 2 };
    const size_t total = 28u + N1 * 8u + N2 * 10u + N3 * 4u;
    uint8_t *    buf   = (uint8_t *) calloc(1, total);
    CHECK(buf != NULL, "orlm: alloc failed");
    if (!buf) return;

    memcpy(buf, "ORLM", 4);
    lm_wr16(buf + 4, 1);   // version
    lm_wr16(buf + 6, 3);   // order
    lm_wr16(buf + 8, V);   // vocab_size
    lm_wr16(buf + 10, EV); // ext_vocab_size
    lm_wr32(buf + 12, N1);
    lm_wr32(buf + 16, N2);
    lm_wr32(buf + 20, N3);
    lm_wr32(buf + 24, 0);

    uint8_t * uni = buf + 28u;
    uint8_t * bi  = uni + N1 * 8u;
    uint8_t * tri = bi + N2 * 10u;

    const float    uni_lp[N1]  = { -1.0f, -1.2f, -1.5f, -2.2f, -2.5f, -2.8f, -9.0f, -1.1f };
    const float    uni_bow[N1] = { -0.1f, -0.2f, -0.3f, -0.4f, -0.4f, -0.4f, -0.2f, 0.0f };
    const uint32_t bi_end[N1]  = { 1u, 2u, 2u, 2u, 2u, 2u, 3u, 3u };
    for (int i = 0; i < N1; ++i) {
        uint8_t * p = uni + (size_t) i * 8u;
        lm_wr16(p + 0, ore_f32_to_f16(uni_lp[i]));
        lm_wr16(p + 2, ore_f32_to_f16(uni_bow[i]));
        lm_wr32(p + 4, bi_end[i]);
    }
    // Bigram 0: w1=0 -> w2=1, tri [0,1)
    lm_wr16(bi + 0 * 10 + 0, 1);
    lm_wr16(bi + 0 * 10 + 2, ore_f32_to_f16(-0.20f));
    lm_wr16(bi + 0 * 10 + 4, ore_f32_to_f16(-0.30f));
    lm_wr32(bi + 0 * 10 + 6, 1u);
    // Bigram 1: w1=1 -> w2=2, tri [1,1)
    lm_wr16(bi + 1 * 10 + 0, 2);
    lm_wr16(bi + 1 * 10 + 2, ore_f32_to_f16(-0.50f));
    lm_wr16(bi + 1 * 10 + 4, ore_f32_to_f16(-0.20f));
    lm_wr32(bi + 1 * 10 + 6, 1u);
    // Bigram 2: w1=6(BOS) -> w2=0, tri [1,2)
    lm_wr16(bi + 2 * 10 + 0, 0);
    lm_wr16(bi + 2 * 10 + 2, ore_f32_to_f16(-0.15f));
    lm_wr16(bi + 2 * 10 + 4, ore_f32_to_f16(-0.10f));
    lm_wr32(bi + 2 * 10 + 6, 2u);

    // Trigram 0: (0, 1) -> 2, lp = -0.35
    lm_wr16(tri + 0 * 4 + 0, 2);
    lm_wr16(tri + 0 * 4 + 2, ore_f32_to_f16(-0.35f));
    // Trigram 1: (6, 0) -> 1, lp = -0.25
    lm_wr16(tri + 1 * 4 + 0, 1);
    lm_wr16(tri + 1 * 4 + 2, ore_f32_to_f16(-0.25f));

    // Validation checks: reject bad magic, truncated buffer, non-monotonic CSR.
    {
        const char * err = NULL;
        buf[0]           = 'X';
        CHECK(ore_bpe_lm_open_bytes(buf, total, &err) == NULL, "orlm: accepted bad magic");
        buf[0] = 'O';
        CHECK(ore_bpe_lm_open_bytes(buf, total - 4, &err) == NULL, "orlm: accepted truncated buffer");
        lm_wr32(uni + 1 * 8 + 4, 0u);  // non-monotonic bi_end[1]=0 < bi_end[0]=1
        CHECK(ore_bpe_lm_open_bytes(buf, total, &err) == NULL, "orlm: accepted non-monotonic CSR");
        lm_wr32(uni + 1 * 8 + 4, 2u);

        // Non-finite F16 scores (NaN / Inf) in unigram, bigram, or trigram tables must be refused.
        uint8_t * f16_targets[3] = { uni + 0, bi + 4, tri + 2 };
        const uint16_t bad_f16[2] = { 0x7E00u, 0x7C00u };  // NaN, +Inf
        for (int ti = 0; ti < 3; ++ti) {
            uint8_t saved[2];
            memcpy(saved, f16_targets[ti], 2);
            for (int bi_idx = 0; bi_idx < 2; ++bi_idx) {
                lm_wr16(f16_targets[ti], bad_f16[bi_idx]);
                CHECK(ore_bpe_lm_open_bytes(buf, total, &err) == NULL,
                      "orlm: accepted non-finite f16 0x%04x at table %d", (unsigned) bad_f16[bi_idx], ti);
            }
            memcpy(f16_targets[ti], saved, 2);
        }
    }

    // Open via both in-memory bytes and mmap file, verify exact trigram/bigram/backoff math.
    const char * err = NULL;
    ore_bpe_lm * lm  = ore_bpe_lm_open_bytes(buf, total, &err);
    CHECK(lm != NULL, "orlm: open_bytes failed: %s", err ? err : "?");
    if (lm) {
        CHECK(ore_bpe_lm_vocab_size(lm) == V && ore_bpe_lm_bos_id(lm) == 6 && ore_bpe_lm_eos_id(lm) == 7,
              "orlm: metadata mismatch");
        const float ln10 = 2.3025850929940459f;
        // Exact trigram hit (0,1)->2: -0.35
        CHECK(fabsf(ore_bpe_lm_log10_prob(lm, 0, 1, 2) - ore_f16_to_f32(ore_f32_to_f16(-0.35f))) < 1e-6f,
              "orlm: trigram hit mismatch");
        // Trigram backoff to bigram (6,0)->2: bi_bow(6,0) + uni_bow(0) + uni_lp(2) = -0.10 + (-0.10) + (-1.50) = -1.70
        const float exp_dbl_bo = ore_f16_to_f32(ore_f32_to_f16(-0.10f)) + ore_f16_to_f32(ore_f32_to_f16(-0.10f)) +
                                 ore_f16_to_f32(ore_f32_to_f16(-1.50f));
        CHECK(fabsf(ore_bpe_lm_log10_prob(lm, 6, 0, 2) - exp_dbl_bo) < 1e-6f,
              "orlm: double backoff mismatch: got %.6f exp %.6f", ore_bpe_lm_log10_prob(lm, 6, 0, 2), exp_dbl_bo);
        // Trigram backoff to seen bigram (0,1)->3: bi_bow(0,1) + uni_bow(1) + uni_lp(3) = -0.30 + (-0.20) + (-2.20) = -2.70
        const float exp_tri_bo = ore_f16_to_f32(ore_f32_to_f16(-0.30f)) + ore_f16_to_f32(ore_f32_to_f16(-0.20f)) +
                                 ore_f16_to_f32(ore_f32_to_f16(-2.20f));
        CHECK(fabsf(ore_bpe_lm_ln_prob(lm, 0, 1, 3) - exp_tri_bo * ln10) < 1e-5f,
              "orlm: ln backoff mismatch");
        // Direct bigram hit (-1, 1)->2: -0.50
        CHECK(fabsf(ore_bpe_lm_log10_prob(lm, -1, 1, 2) - ore_f16_to_f32(ore_f32_to_f16(-0.50f))) < 1e-6f,
              "orlm: bigram hit mismatch");
        // Direct unigram (-1, -1)->4: -2.50
        CHECK(fabsf(ore_bpe_lm_log10_prob(lm, -1, -1, 4) - ore_f16_to_f32(ore_f32_to_f16(-2.50f))) < 1e-6f,
              "orlm: unigram hit mismatch");
        // OOB floor
        CHECK(fabsf(ore_bpe_lm_log10_prob(lm, 0, 1, 99) - (-12.0f)) < 1e-6f, "orlm: OOB floor mismatch");
    }

    // Also test mmap open via temp file next to scratch_path.
    if (scratch_path && *scratch_path) {
        char lm_path[4096];
        snprintf(lm_path, sizeof lm_path, "%s.orlm", scratch_path);
        FILE * f = fopen(lm_path, "wb");
        if (f) {
            fwrite(buf, 1, total, f);
            fclose(f);
            ore_bpe_lm * mlm = ore_bpe_lm_open(lm_path, &err);
            CHECK(mlm != NULL, "orlm: mmap open failed: %s", err ? err : "?");
            if (mlm && lm) {
                CHECK(fabsf(ore_bpe_lm_ln_prob(mlm, 0, 1, 2) - ore_bpe_lm_ln_prob(lm, 0, 1, 2)) < 1e-7f,
                      "orlm: mmap vs bytes mismatch");
            }
            ore_bpe_lm_close(mlm);
            remove(lm_path);
        }
    }

    // Optional real 5.37 MB starter_en_ru_el_3gram.orlm parity check (runs whenever artifact is present).
    {
        const char * real_path = getenv("ORE_TEST_ORLM");
        if (!real_path || !*real_path) {
            real_path = "/var/lib/wolf-dev/.openramble/antigravity/crowded-rooms-v5/v52_lab/artifacts/starter_en_ru_el_3gram.orlm";
        }
        ore_bpe_lm * rlm = ore_bpe_lm_open(real_path, NULL);
        if (rlm) {
            CHECK(ore_bpe_lm_vocab_size(rlm) == 8192 && ore_bpe_lm_bos_id(rlm) == 8192, "orlm_real: vocab mismatch");
            // Exact Python CompactBPELM.ln_prob() golden references across EN (TRI), RU (TRI + BI), EL (UNI_BO):
            CHECK(fabsf(ore_bpe_lm_ln_prob(rlm, 373, 337, 1605) - (-0.2871204f)) < 1e-4f, "orlm_real: EN trigram mismatch");
            CHECK(fabsf(ore_bpe_lm_ln_prob(rlm, 8192, 6665, 3504) - (-2.5207011f)) < 1e-4f, "orlm_real: RU trigram mismatch");
            CHECK(fabsf(ore_bpe_lm_ln_prob(rlm, 4589, 7941, 420) - (-4.4230321f)) < 1e-4f, "orlm_real: RU bigram mismatch");
            CHECK(fabsf(ore_bpe_lm_ln_prob(rlm, 1612, 7899, 1823) - (-11.9882271f)) < 1e-4f, "orlm_real: EL backoff mismatch");
            ore_bpe_lm_close(rlm);
        }
    }

    // 2. ALSD++ Eq.(3) inside ore_decode_beam(beam=4):
    //    Fix phonetic substitution (tok 3 -> tok 2) under competitive blank without blank deletion!
    if (lm) {
        enum { H = 4, L = 1, JH = 16, NT = 7, ND = 5 };
        const char * pieces[NT] = {
            "\xE2\x96\x81""in", "\xE2\x96\x81""the", "\xE2\x96\x81""cafe",
            "\xE2\x96\x81""cave", "\xE2\x96\x81""cove", "\xE2\x96\x81""cope", "<blank>"
        };
        uint32_t plen[NT];
        uint8_t  ptype[NT];
        for (int i = 0; i < NT; ++i) {
            plen[i]  = (uint32_t) strlen(pieces[i]);
            ptype[i] = (i == NT - 1) ? 3 : 1;
        }
        struct ore_model m;
        memset(&m, 0, sizeof m);
        m.pred_hidden     = H;
        m.pred_layers     = L;
        m.joint_hidden    = JH;
        m.n_token_cls     = NT;
        m.blank_id        = NT - 1;
        m.n_dur           = ND;
        m.joint_n         = NT + ND;
        m.max_symbols     = 10;
        m.mel.sample_rate = 16000;
        m.mel.hop_length  = 160;
        m.vocab.n_tokens  = NT;
        m.vocab.piece     = pieces;
        m.vocab.piece_len = plen;
        m.vocab.type      = ptype;
        m.vocab.unk_id    = -1;
        for (int i = 0; i < ND; ++i) m.durations[i] = i;

        float * z_embed = (float *) calloc((size_t) NT * H, sizeof(float));
        float * z_wx    = (float *) calloc((size_t) 4 * H * H, sizeof(float));
        float * z_wh    = (float *) calloc((size_t) 4 * H * H, sizeof(float));
        float * z_lb    = (float *) calloc((size_t) 4 * H, sizeof(float));
        float * z_pw    = (float *) calloc((size_t) JH * H, sizeof(float));
        float * z_pb    = (float *) calloc((size_t) JH, sizeof(float));
        float * eye_ow  = (float *) calloc((size_t) JH * JH, sizeof(float));
        float * z_ob    = (float *) calloc((size_t) JH, sizeof(float));
        for (int i = 0; i < JH; ++i) eye_ow[i * JH + i] = 1.0f;

        m.embed.f32      = z_embed;
        m.lstm_wx[0].f32 = z_wx;
        m.lstm_wh[0].f32 = z_wh;
        m.lstm_b         = z_lb;
        m.pred_w.f32     = z_pw;
        m.pred_b         = z_pb;
        m.out_w.f32      = eye_ow;
        m.out_b          = z_ob;

        struct ore_session s;
        memset(&s, 0, sizeof s);
        s.m          = &m;
        s.k          = &ore_kernels_generic;
        s.n_threads  = 1;
        s.beam_width = 4;

        float proj[3 * JH];
        memset(proj, 0, sizeof proj);
        // Frame 0: tok 0 ("▁in") clean win
        proj[0 * JH + 0] = 10.0f; proj[0 * JH + 6] = 1.0f; proj[0 * JH + NT + 1] = 10.0f;
        // Frame 1: tok 1 ("▁the") clean win
        proj[1 * JH + 1] = 10.0f; proj[1 * JH + 6] = 1.0f; proj[1 * JH + NT + 1] = 10.0f;
        // Frame 2: phonetic confusion under competitive blank!
        // tok 3 ("▁cave") leads tok 2 ("▁cafe") by +0.18 nats, with blank close at 7.92.
        // Without LM -> emits [0, 1, 3].
        // With naive uncompensated SF (lam=0.25) -> blank (-1.211) beats tok 2 (-1.333) => BLANK DELETION!
        // With ALSD++ Eq.(3) (lam=0.25) -> eff_blank (-1.514) < tok 2 (-1.421) => emits [0, 1, 2]!
        proj[2 * JH + 3]      = 8.18f;
        proj[2 * JH + 2]      = 8.00f;
        proj[2 * JH + 6]      = 7.92f;
        proj[2 * JH + NT + 1] = 10.0f;

        s.dec.ext_enc_proj = proj;
        CHECK(ore_decode(&s, NULL, 3, ORE_SCAN_NONE), "alsd: no-LM decode failed");
        CHECK(s.dec.n_raw == 3 && s.dec.raw[2].id == 3,
              "alsd: baseline without LM expected [0,1,3], got n=%d [%d,%d,%d]", s.dec.n_raw,
              s.dec.n_raw > 0 ? s.dec.raw[0].id : -1,
              s.dec.n_raw > 1 ? s.dec.raw[1].id : -1,
              s.dec.n_raw > 2 ? s.dec.raw[2].id : -1);

        ore_session_set_bpe_lm(&s, lm, 0.25f, 0.0f);
        CHECK(ore_decode(&s, NULL, 3, ORE_SCAN_NONE), "alsd: LM decode failed");
        CHECK(s.dec.n_raw == 3 && s.dec.raw[0].id == 0 && s.dec.raw[1].id == 1 && s.dec.raw[2].id == 2,
              "alsd: ALSD++ Eq.(3) must fix substitution without blank deletion; expected [0,1,2], got n=%d [%d,%d,%d]",
              s.dec.n_raw,
              s.dec.n_raw > 0 ? s.dec.raw[0].id : -1,
              s.dec.n_raw > 1 ? s.dec.raw[1].id : -1,
              s.dec.n_raw > 2 ? s.dec.raw[2].id : -1);

        // Blank-majority frame (p_blank ~ 0.60 > 0.40 total non-blank mass) must NOT
        // hallucinate even with strong LM preference on tok 2 (mass preservation ceiling).
        proj[2 * JH + 3] = 7.3f;
        proj[2 * JH + 2] = 7.4f;
        proj[2 * JH + 6] = 8.5f;
        CHECK(ore_decode(&s, NULL, 3, ORE_SCAN_NONE), "alsd: near-blank LM decode failed");
        CHECK(s.dec.n_raw == 2 && s.dec.raw[0].id == 0 && s.dec.raw[1].id == 1,
              "alsd: LM hallucinated token on blank-majority frame; expected [0,1], got n=%d", s.dec.n_raw);

        // Mass-preservation check: a clear p(non_blank)=0.60 speech frame for a rare
        // token (tok 4, ln p_LM ~ -6.9 nats, plus weak runner-up tok 5) must NOT drop
        // to blank (p_blank=0.40) under lm_weight=0.25, lm_bonus=0.0!
        memset(proj + 2 * JH, 0, sizeof(float) * JH);
        proj[2 * JH + 4]      = 8.32f;  // p ~ 0.54
        proj[2 * JH + 5]      = 6.12f;  // p ~ 0.06  (total non-blank mass ~ 0.60)
        proj[2 * JH + 6]      = 8.00f;  // p_blank ~ 0.40
        proj[2 * JH + NT + 1] = 10.0f;
        CHECK(ore_decode(&s, NULL, 3, ORE_SCAN_NONE), "alsd: mass-preserving rare-token decode failed");
        CHECK(s.dec.n_raw == 3 && s.dec.raw[0].id == 0 && s.dec.raw[1].id == 1 && s.dec.raw[2].id == 4,
              "alsd: LM dropped p(non_blank)=0.60 rare speech frame to blank; expected [0,1,4], got n=%d last=%d",
              s.dec.n_raw, s.dec.n_raw > 0 ? s.dec.raw[s.dec.n_raw - 1].id : -1);

        // Candidate expansion check: with beam_width=2, put tok 2 at acoustic rank #3
        // (behind tok 3=8.25 and tok 4=8.15); widening k_cand before LM rerank must rescue tok 2!
        memset(proj + 2 * JH, 0, sizeof(float) * JH);
        s.beam_width          = 2;
        proj[2 * JH + 3]      = 8.25f;
        proj[2 * JH + 4]      = 8.15f;
        proj[2 * JH + 2]      = 8.00f;
        proj[2 * JH + 6]      = 7.00f;
        proj[2 * JH + NT + 1] = 10.0f;
        CHECK(ore_decode(&s, NULL, 3, ORE_SCAN_NONE), "alsd: beam=2 rank-3 rescue decode failed");
        CHECK(s.dec.n_raw == 3 && s.dec.raw[2].id == 2,
              "alsd: LM candidate rerank failed to promote acoustic rank-3 token; expected [0,1,2], got n=%d last=%d",
              s.dec.n_raw, s.dec.n_raw > 0 ? s.dec.raw[s.dec.n_raw - 1].id : -1);

        ore_session_set_bpe_lm(&s, NULL, 0.0f, 0.0f);
        free(s.dec.pm_slot);
        ore_qact_free(&s.dec.span_qact);
        ore_span_free(&s.dec);
        ore_buf * dbuf[] = { &s.dec.enc_proj, &s.dec.pred_proj, &s.dec.state,       &s.dec.logits,     &s.dec.probs,
                             &s.dec.boosted,  &s.dec.gates,     &s.dec.recur,       &s.dec.act,        &s.dec.x,
                             &s.dec.span_act, &s.dec.span_log,  &s.dec.span_pre_hc, &s.dec.span_pre_p0 };
        for (size_t i = 0; i < sizeof(dbuf) / sizeof(dbuf[0]); ++i) ore_free(dbuf[i]->p);
        free(s.dec.raw);
        free(z_embed); free(z_wx); free(z_wh); free(z_lb);
        free(z_pw); free(z_pb); free(eye_ow); free(z_ob);
    }

    ore_bpe_lm_close(lm);
    free(buf);
}

// Adds a quantized Q4_K (type=12) or Q8_0 (type=8) tensor with deterministic
// non-zero scales & payloads so mixed-quant models exercise real SIMD kernels.
static void ts_add_quant_tensor(ts_gguf_tensor * arr, int * count, const char * name, uint32_t type,
                                uint32_t n_dims, uint64_t d0, uint64_t d1, uint64_t d2, uint64_t d3,
                                uint8_t seed) {
    ts_gguf_tensor * t = &arr[(*count)++];
    memset(t, 0, sizeof(*t));
    snprintf(t->name, sizeof t->name, "%s", name);
    t->n_dims  = n_dims;
    t->dims[0] = d0;
    t->dims[1] = d1;
    t->dims[2] = d2;
    t->dims[3] = d3;
    t->type    = type;
    size_t ne  = 1;
    for (uint32_t i = 0; i < n_dims; ++i) ne *= (size_t) t->dims[i];
    if (type == ORE_T_Q4_K) {
        const size_t nb = ne / ORE_Q4K_BLOCK;
        t->bytes        = nb * ORE_Q4K_BYTES;
        t->data         = calloc(1, t->bytes);
        if (t->data) {
            const uint16_t d_f16 = ore_f32_to_f16(0.01f);
            for (size_t b = 0; b < nb; ++b) {
                uint8_t * blk = (uint8_t *) t->data + b * ORE_Q4K_BYTES;
                memcpy(blk, &d_f16, 2);
                memset(blk + 4, 1, 8);  // unit group scales
                for (int i = 0; i < 128; ++i) blk[16 + i] = (uint8_t) (0x21u ^ ((seed + (uint8_t) i) & 0x33u));
            }
        }
    } else if (type == ORE_T_Q8_0) {
        const size_t nb = ne / ORE_Q80_BLOCK;
        t->bytes        = nb * ORE_Q80_BYTES;
        t->data         = calloc(1, t->bytes);
        if (t->data) {
            const uint16_t d_f16 = ore_f32_to_f16(0.005f);
            for (size_t b = 0; b < nb; ++b) {
                uint8_t * blk = (uint8_t *) t->data + b * ORE_Q80_BYTES;
                memcpy(blk, &d_f16, 2);
                for (int i = 0; i < 32; ++i) {
                    const int v = (((int) seed + i + (int) b) % 7) - 3;
                    blk[2 + i]  = (uint8_t) (int8_t) v;
                }
            }
        }
    }
}

// A caller that says at the n-th look that somebody waits now, or that the run is to end.
typedef struct {
    ore_session * s;
    int           asked, wait_at, stop_at;
} again_probe;

typedef struct { int answer, asked, later, later_at; } enough_probe;

static int enough_probed(const char * text, void * user) {
    enough_probe * p = (enough_probe *) user;
    if (!text) return ++p->later >= p->later_at;
    p->asked += text[0] != '\0';
    return p->answer;
}

static int again_probed(void * user) {
    again_probe * p = (again_probe *) user;
    ++p->asked;
    if (p->asked >= p->wait_at) ore_session_set_awaited(p->s, 1);
    return p->asked >= p->stop_at;
}

static void test_42l_mixed_quant_and_ts(const char * scratch) {
    // Genuine 42-layer Parakeet TDT GGUF exercising:
    //  - n_layers = 42 (> 32, verifying zero 24L/32L limits in loader, encoder, pos cache, FiLM/FDDT)
    //  - Mixed quantization: Q4_K on layers 0..32, heterogeneous Q4_K/Q8_0 QKV on layer 33,
    //    Q8_0 on top 8 layers 34..41 (Q4_plus_top8) + Q8_0 zero-copy decoder/joint (Q4_plus_heads)
    //  - Target-Speaker FiLM (F16) + FDDT (F32) on all 42 layers, Lock OFF vs Lock ON,
    //    non-zero fddt_frame_offset, and beam=4 + mass-preserving .orlm LM.
    enum { NL = 42, D = 256, NH = 4, DFF = 256, KK = 9, NMEL = 16, SC = 16, PH = 32, JH = 32, PV = 3, ND = 2, R = 4 };
    const int        max_t = 64 + NL * 40;
    ts_gguf_tensor * ts    = (ts_gguf_tensor *) calloc((size_t) max_t, sizeof(ts_gguf_tensor));
    CHECK(ts != NULL, "42l: tensor table alloc failed");
    if (!ts) return;
    int nt = 0;

    float ones_d[D], ones_sc[SC];
    for (int i = 0; i < D; ++i) ones_d[i] = 1.0f;
    for (int i = 0; i < SC; ++i) ones_sc[i] = 1.0f;
    float c0w[3 * 3 * 1 * SC], c3w[SC * SC];
    for (int i = 0; i < 3 * 3 * SC; ++i) c0w[i] = 0.04f * (float) ((i % 5) - 2);
    for (int i = 0; i < SC * SC; ++i) c3w[i] = (i % (SC + 1) == 0) ? 0.25f : 0.02f;

    ts_add_tensor(ts, &nt, "enc.pre_encode.conv.0.weight", 0, 4, 3, 3, 1, SC, c0w);
    ts_add_tensor(ts, &nt, "enc.pre_encode.conv.0.bias", 0, 1, SC, 0, 0, 0, ones_sc);
    ts_add_tensor(ts, &nt, "enc.pre_encode.conv.2.weight", 0, 4, 3, 3, 1, SC, c0w);
    ts_add_tensor(ts, &nt, "enc.pre_encode.conv.2.bias", 0, 1, SC, 0, 0, 0, ones_sc);
    ts_add_tensor(ts, &nt, "enc.pre_encode.conv.3.weight", 0, 4, 1, 1, SC, SC, c3w);
    ts_add_tensor(ts, &nt, "enc.pre_encode.conv.3.bias", 0, 1, SC, 0, 0, 0, NULL);
    ts_add_tensor(ts, &nt, "enc.pre_encode.conv.5.weight", 0, 4, 3, 3, 1, SC, c0w);
    ts_add_tensor(ts, &nt, "enc.pre_encode.conv.5.bias", 0, 1, SC, 0, 0, 0, ones_sc);
    ts_add_tensor(ts, &nt, "enc.pre_encode.conv.6.weight", 0, 4, 1, 1, SC, SC, c3w);
    ts_add_tensor(ts, &nt, "enc.pre_encode.conv.6.bias", 0, 1, SC, 0, 0, 0, NULL);
    ts_add_quant_tensor(ts, &nt, "enc.pre_encode.out.weight", ORE_T_Q8_0, 2, SC * (NMEL / 8), D, 0, 0, 1);
    ts_add_tensor(ts, &nt, "enc.pre_encode.out.bias", 0, 1, D, 0, 0, 0, NULL);

    float w1[R * 256], b1[R], w2[2 * D * R], b2[2 * D], fw[2 * D * 4], fb[2 * D];
    for (int i = 0; i < R * 256; ++i) w1[i] = 0.03f * sinf((float) (i + 1) * 0.11f);
    for (int i = 0; i < R; ++i) b1[i] = 0.05f * (float) (i - 1);
    for (int i = 0; i < 2 * D * R; ++i) w2[i] = 0.04f * cosf((float) (i + 1) * 0.17f);
    for (int i = 0; i < 2 * D; ++i) b2[i] = 0.02f * (float) ((i % 5) - 2);
    for (int i = 0; i < 2 * D * 4; ++i) fw[i] = 0.08f * sinf((float) (i + 1) * 0.23f);
    for (int i = 0; i < 2 * D; ++i) fb[i] = -0.01f + 0.005f * (float) (i % 5);

    for (int l = 0; l < NL; ++l) {
        char           n[96];
        const uint32_t qt   = (l >= 34) ? ORE_T_Q8_0 : ORE_T_Q4_K;
        const uint32_t qt_k = (l >= 33) ? ORE_T_Q8_0 : ORE_T_Q4_K;  // layer 33 mixes Q4_K q + Q8_0 k/v!
        const uint8_t  sd   = (uint8_t) (l + 3);
#define BN42(s) (snprintf(n, sizeof n, "enc.blocks.%d." s, l), n)
        ts_add_tensor(ts, &nt, BN42("norm_ff1.weight"), 0, 1, D, 0, 0, 0, ones_d);
        ts_add_tensor(ts, &nt, BN42("norm_ff1.bias"), 0, 1, D, 0, 0, 0, NULL);
        ts_add_quant_tensor(ts, &nt, BN42("ff1.linear1.weight"), qt, 2, D, DFF, 0, 0, sd);
        ts_add_quant_tensor(ts, &nt, BN42("ff1.linear2.weight"), qt, 2, DFF, D, 0, 0, (uint8_t) (sd + 1));
        ts_add_tensor(ts, &nt, BN42("norm_attn.weight"), 0, 1, D, 0, 0, 0, ones_d);
        ts_add_tensor(ts, &nt, BN42("norm_attn.bias"), 0, 1, D, 0, 0, 0, NULL);
        ts_add_quant_tensor(ts, &nt, BN42("attn.linear_q.weight"), qt, 2, D, D, 0, 0, sd);
        ts_add_quant_tensor(ts, &nt, BN42("attn.linear_k.weight"), qt_k, 2, D, D, 0, 0, (uint8_t) (sd + 2));
        ts_add_quant_tensor(ts, &nt, BN42("attn.linear_v.weight"), qt_k, 2, D, D, 0, 0, (uint8_t) (sd + 3));
        ts_add_quant_tensor(ts, &nt, BN42("attn.linear_out.weight"), qt, 2, D, D, 0, 0, sd);
        ts_add_quant_tensor(ts, &nt, BN42("attn.linear_pos.weight"), qt, 2, D, D, 0, 0, sd);
        ts_add_tensor(ts, &nt, BN42("attn.pos_bias_u"), 0, 2, D / NH, NH, 0, 0, NULL);
        ts_add_tensor(ts, &nt, BN42("attn.pos_bias_v"), 0, 2, D / NH, NH, 0, 0, NULL);
        ts_add_tensor(ts, &nt, BN42("norm_conv.weight"), 0, 1, D, 0, 0, 0, ones_d);
        ts_add_tensor(ts, &nt, BN42("norm_conv.bias"), 0, 1, D, 0, 0, 0, NULL);
        ts_add_quant_tensor(ts, &nt, BN42("conv.pointwise1.weight"), qt, 3, 1, D, 2 * D, 0, sd);
        ts_add_quant_tensor(ts, &nt, BN42("conv.pointwise2.weight"), qt, 3, 1, D, D, 0, sd);
        ts_add_tensor(ts, &nt, BN42("conv.depthwise.weight"), 0, 3, KK, 1, D, 0, NULL);
        ts_add_tensor(ts, &nt, BN42("conv.bn.weight"), 0, 1, D, 0, 0, 0, ones_d);
        ts_add_tensor(ts, &nt, BN42("conv.bn.bias"), 0, 1, D, 0, 0, 0, NULL);
        ts_add_tensor(ts, &nt, BN42("conv.bn.running_mean"), 0, 1, D, 0, 0, 0, NULL);
        ts_add_tensor(ts, &nt, BN42("conv.bn.running_var"), 0, 1, D, 0, 0, 0, ones_d);
        ts_add_tensor(ts, &nt, BN42("norm_ff2.weight"), 0, 1, D, 0, 0, 0, ones_d);
        ts_add_tensor(ts, &nt, BN42("norm_ff2.bias"), 0, 1, D, 0, 0, 0, NULL);
        ts_add_quant_tensor(ts, &nt, BN42("ff2.linear1.weight"), qt, 2, D, DFF, 0, 0, sd);
        ts_add_quant_tensor(ts, &nt, BN42("ff2.linear2.weight"), qt, 2, DFF, D, 0, 0, sd);
        ts_add_tensor(ts, &nt, BN42("norm_out.weight"), 0, 1, D, 0, 0, 0, ones_d);
        ts_add_tensor(ts, &nt, BN42("norm_out.bias"), 0, 1, D, 0, 0, 0, NULL);
#undef BN42
#define TN42(s) (snprintf(n, sizeof n, "enc.layers.%d." s, l), n)
        ts_add_tensor(ts, &nt, TN42("spk_film.w1"), 1, 2, 256, R, 0, 0, w1);
        ts_add_tensor(ts, &nt, TN42("spk_film.b1"), 1, 1, R, 0, 0, 0, b1);
        ts_add_tensor(ts, &nt, TN42("spk_film.w2"), 1, 2, R, 2 * D, 0, 0, w2);
        ts_add_tensor(ts, &nt, TN42("spk_film.b2"), 1, 1, 2 * D, 0, 0, 0, b2);
        ts_add_tensor(ts, &nt, TN42("spk_fddt.w"), 0, 2, 4, 2 * D, 0, 0, fw);
        ts_add_tensor(ts, &nt, TN42("spk_fddt.b"), 0, 1, 2 * D, 0, 0, 0, fb);
#undef TN42
    }

    // Q8_0 zero-copy decoder & joint (matching Q4_plus_heads / Q8_0).
    ts_add_quant_tensor(ts, &nt, "pred.embed.weight", ORE_T_Q8_0, 2, PH, PV, 0, 0, 5);
    ts_add_quant_tensor(ts, &nt, "pred.lstm.0.Wx", ORE_T_Q8_0, 2, PH, 4 * PH, 0, 0, 6);
    ts_add_quant_tensor(ts, &nt, "pred.lstm.0.Wh", ORE_T_Q8_0, 2, PH, 4 * PH, 0, 0, 7);
    ts_add_tensor(ts, &nt, "pred.lstm.0.bias", 0, 1, 4 * PH, 0, 0, 0, NULL);
    ts_add_quant_tensor(ts, &nt, "joint.enc.weight", ORE_T_Q8_0, 2, D, JH, 0, 0, 8);
    ts_add_tensor(ts, &nt, "joint.enc.bias", 0, 1, JH, 0, 0, 0, NULL);
    ts_add_quant_tensor(ts, &nt, "joint.pred.weight", ORE_T_Q8_0, 2, PH, JH, 0, 0, 9);
    ts_add_tensor(ts, &nt, "joint.pred.bias", 0, 1, JH, 0, 0, 0, NULL);
    ts_add_quant_tensor(ts, &nt, "joint.out.weight", ORE_T_Q8_0, 2, JH, PV + ND, 0, 0, 10);
    float out_b[PV + ND] = { 0.0f, 0.0f, 3.0f, 0.0f, 4.0f };
    ts_add_tensor(ts, &nt, "joint.out.bias", 0, 1, PV + ND, 0, 0, 0, out_b);

    ts_bytebuf kv   = { 0 };
    uint64_t   n_kv = 0;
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
    bb_u32(&kv, 9); bb_u32(&kv, 8); bb_u64(&kv, PV); bb_str(&kv, "a"); bb_str(&kv, "b"); bb_str(&kv, "<blk>"); ++n_kv;
    bb_kv_u32(&kv, "openramble.ts.has_film", 1); ++n_kv;
    bb_kv_u32(&kv, "openramble.ts.film_dim", 256); ++n_kv;
    bb_kv_u32(&kv, "openramble.ts.film_rank", R); ++n_kv;
    bb_kv_u32(&kv, "openramble.ts.has_fddt", 1); ++n_kv;
    bb_kv_u32(&kv, "openramble.ts.fddt_dim", 4); ++n_kv;

    ts_bytebuf out = { 0 };
    bb_push(&out, "GGUF", 4);
    bb_u32(&out, 3);
    bb_u64(&out, (uint64_t) nt);
    bb_u64(&out, n_kv);
    bb_push(&out, kv.data, kv.len);
    free(kv.data);

    uint64_t data_off = 0;
    for (int i = 0; i < nt; ++i) {
        bb_str(&out, ts[i].name);
        bb_u32(&out, ts[i].n_dims);
        for (uint32_t d = 0; d < ts[i].n_dims; ++d) bb_u64(&out, ts[i].dims[d]);
        bb_u32(&out, ts[i].type);
        bb_u64(&out, data_off);
        data_off = (data_off + ts[i].bytes + 31u) & ~(uint64_t) 31u;
    }
    while (out.len & 31u) bb_u8(&out, 0);
    for (int i = 0; i < nt; ++i) {
        bb_push(&out, ts[i].data, ts[i].bytes);
        while (out.len & 31u) bb_u8(&out, 0);
        free(ts[i].data);
    }
    free(ts);

    char path42[4096];
    snprintf(path42, sizeof path42, "%s.42l.gguf", scratch);
    const int wrote = write_file(path42, out.data, out.len);
    free(out.data);
    CHECK(wrote, "42l: write synthetic 42L mixed-quant GGUF failed");
    if (!wrote) return;

    const char * err = NULL;
    ore_model *  m   = ore_model_open(path42, &err);
    CHECK(m != NULL, "42l: ore_model_open failed: %s", err ? err : "?");
    if (m) {
        CHECK(m->n_layers == 42, "42l: expected n_layers==42, got %d", m->n_layers);
        CHECK(ore_model_has_speaker_cond(m) == 1, "42l: expected speaker cond == 1");
        CHECK(m->blocks[0].ff1_l1.type == ORE_T_Q4_K && m->blocks[33].att_q.type == ORE_T_Q4_K &&
                  m->blocks[33].att_k.type == ORE_T_Q8_0 && m->blocks[34].ff1_l1.type == ORE_T_Q8_0 &&
                  m->blocks[41].att_out.type == ORE_T_Q8_0,
              "42l: mixed Q4_K/Q8_0 layer types mismatch");
        CHECK(m->blocks[41].has_spk_film == 1 && m->blocks[41].has_spk_fddt == 1,
              "42l: layer 41 TS FiLM/FDDT missing");
        CHECK(m->out_w.q80 != NULL && m->pred_w.q80 != NULL && m->embed.q80 != NULL,
              "42l: Q8_0 decoder/joint must stay zero-copy mmap");

        ore_session * s = ore_session_open(m, 2);
        CHECK(s != NULL, "42l: ore_session_open failed");
        if (s) {
            enum { NS = 8000 };
            float clip[NS];
            for (int i = 0; i < NS; ++i) {
                const float t = (float) i / 16000.0f;
                clip[i]       = 0.2f * sinf(2.0f * 3.14159265f * 240.0f * t) + 0.1f * cosf(2.0f * 3.14159265f * 610.0f * t);
            }
            const float * enc = NULL;
            int           T0  = 0;
            CHECK(ore_encode(s, clip, NS, &enc, &T0) && T0 > 0, "42l: Lock-OFF encode failed");
            float * off_copy = (T0 > 0 && enc) ? (float *) malloc((size_t) T0 * D * sizeof(float)) : NULL;
            int     all_fin  = 1;
            if (off_copy) {
                memcpy(off_copy, enc, (size_t) T0 * D * sizeof(float));
                for (int i = 0; i < T0 * D; ++i) {
                    if (!isfinite(off_copy[i])) all_fin = 0;
                }
            }
            CHECK(all_fin, "42l: non-finite Lock-OFF encoder output");

            // Lock ON across all 42 layers + non-zero fddt_frame_offset check.
            float emb[256];
            for (int i = 0; i < 256; ++i) emb[i] = sinf((float) (i + 1) * 0.13f);
            float fddt[24 * 4];
            for (int t = 0; t < 24; ++t) {
                fddt[t * 4 + 0] = (t < 4) ? -0.4f : 0.7f;
                fddt[t * 4 + 1] = (t < 4) ? -0.3f : 0.65f;
                fddt[t * 4 + 2] = 0.2f;
                fddt[t * 4 + 3] = 1.0f;
            }
            CHECK(ore_session_set_speaker_cond(s, emb, fddt, 24) == (int) ORE_OK, "42l: set speaker cond failed");
            int T1 = 0;
            CHECK(ore_encode(s, clip, NS, &enc, &T1) && T1 == T0, "42l: Lock-ON encode failed");
            float diff_on_off = 0.0f;
            if (off_copy && enc && T1 == T0) {
                for (int i = 0; i < T1 * D; ++i) {
                    if (!isfinite(enc[i])) all_fin = 0;
                    const float df = fabsf(enc[i] - off_copy[i]);
                    if (df > diff_on_off) diff_on_off = df;
                }
            }
            CHECK(all_fin && diff_on_off > 1e-3f,
                  "42l: Lock-ON FiLM/FDDT across 42 layers invalid (fin=%d diff=%.6g)", all_fin, (double) diff_on_off);

            // End-to-end ore_run under both beam=1 and beam=4 (token_reward=0.0f).
            ore_session_set_beam_width(s, 1);
            CHECK(ore_run(s, clip, NS) == ORE_OK, "42l: ore_run beam=1 failed");
            ore_session_set_beam_width(s, 4);
            ore_session_set_token_reward(s, 0.0f);
            CHECK(ore_run(s, clip, NS) == ORE_OK, "42l: ore_run beam=4 failed");

            // Heard twice: the times stay inside the clip, and no time to spare means one listen.
            ore_session_set_speaker_cond(s, NULL, NULL, 0);
            ore_session_set_beam_width(s, 1);
            ore_session_set_blank_bias(s, 8.0f);  // so that this model of made-up weights writes something
            CHECK(ore_run(s, clip, NS) == ORE_OK && ore_token_count(s) > 0, "42l: one listen failed");
            const int n_once = ore_token_count(s);
            ore_token first  = { 0 }, now = { 0 };
            ore_token_at(s, 0, &first);
            ore_session_set_listening_again(s, -1);
            CHECK(ore_run(s, clip, NS) == ORE_OK, "42l: two listens failed");
            for (int i = 0; ore_token_at(s, i, &now); ++i) {
                CHECK(now.t0_ms >= 0 && now.t1_ms <= 1000 * NS / 16000 + 80, "42l: a time after the end of the clip");
            }
            // Somebody else reads the clip too: the first text is enough, or it is not.
            enough_probe enough = { .answer = 1, .later_at = 1000000 };
            ore_session_set_enough(s, enough_probed, &enough);
            CHECK(ore_run(s, clip, NS) == ORE_OK && ore_token_count(s) == n_once && enough.asked == 1,
                  "42l: enough was heard, and it went on listening");
            CHECK(ore_token_at(s, 0, &now) && now.confidence == first.confidence, "42l: enough changed the words");
            enough.answer = 0;
            CHECK(ore_run(s, clip, NS) == ORE_OK && enough.asked == 2 && enough.later > 0,
                  "42l: nobody asked whether it was enough");
            enough.later_at = 1;
            enough.later    = 0;
            CHECK(ore_run(s, clip, NS) == ORE_OK && ore_token_count(s) == n_once && enough.later <= 3,
                  "42l: enough while it listened again, and it went on");
            CHECK(ore_token_at(s, 0, &now) && now.confidence == first.confidence, "42l: enough late changed the words");
            ore_session_set_enough(s, NULL, NULL);
            CHECK(ore_run(s, clip, NS) == ORE_OK && enough.asked == 3, "42l: asked after all");
            // Nobody waits: the caller's word that somebody does ends the second listen, not the run.
            again_probe asked_again = { .s = s, .wait_at = 1000000, .stop_at = 1000000 };
            ore_session_set_listening_again(s, 1);
            ore_session_set_abort(s, again_probed, &asked_again);
            CHECK(ore_run(s, clip, NS) == ORE_OK && ore_token_count(s) == n_once, "42l: awaited, a listen too many");
            const int once = asked_again.asked;
            ore_session_set_awaited(s, 0);
            asked_again.asked = 0;
            CHECK(ore_run(s, clip, NS) == ORE_OK && 2 * asked_again.asked > 3 * once, "42l: nobody waits, and it was heard once");
            ore_session_set_awaited(s, 0);
            asked_again = (again_probe) { .s = s, .wait_at = once + 2, .stop_at = 1000000 };
            CHECK(ore_run(s, clip, NS) == ORE_OK && ore_token_count(s) == n_once && 2 * asked_again.asked < 3 * once,
                  "42l: somebody waits, and it went on listening");
            ore_session_set_awaited(s, 0);
            asked_again = (again_probe) { .s = s, .wait_at = 1000000, .stop_at = once + 2 };
            CHECK(ore_run(s, clip, NS) == ORE_ERR_ABORTED, "42l: the caller could not stop a second listen");
            ore_session_set_abort(s, NULL, NULL);
            ore_session_set_awaited(s, 1);
            ore_session_set_listening_again(s, 0);
            CHECK(ore_run(s, clip, NS) == ORE_OK && ore_token_count(s) == n_once, "42l: a later single listen changed");
            CHECK(ore_token_at(s, 0, &now) == (n_once > 0) && (!n_once || now.confidence == first.confidence),
                  "42l: a later single listen changed its words");
            ore_session_set_blank_bias(s, 0.0f);

            free(off_copy);
            ore_session_close(s);
        }
        ore_model_close(m);
    }
    remove(path42);
}

static void test_fast_beam_and_dynamic_lm_gate(void) {
    // 1. Unit-test UTF-8 script classification across EN, RU, EL, diacritic EU, non-RU Cyrillic, and neutral pieces.
    {
        const char * pieces[] = {
            "\xE2\x96\x81hello",                                // 0: ASCII EN
            "don't",                                            // 1: ASCII EN + apostrophe
            "\xE2\x96\x81\xD0\xBF\xD1\x80\xD0\xB8\xD0\xB2\xD0\xB5\xD1\x82",  // 2: "▁привет" RU
            "\xD1\x91\xD0\xB6\xD0\xB8\xD0\xBA",                 // 3: "ёжик" RU
            "\xE2\x96\x81\xCE\xBA\xCE\xB1\xCE\xBB\xCE\xB7\xCE\xBC\xCE\xAD\xCF\x81\xCE\xB1",  // 4: "▁καλημέρα" EL
            "\xCE\xBB\xCF\x8C\xCE\xB3\xCE\xBF\xCF\x82",         // 5: "λόγος" EL with final sigma
            "\xE2\x96\x81""f\xC3\xBCr",                         // 6: "▁für" DE
            "\xE2\x96\x81hyv\xC3\xA4",                          // 7: "▁hyvä" FI
            "\xE2\x96\x81""caf\xC3\xA9",                        // 8: "▁café" FR
            "\xE2\x96\x81\xC5\x82\xC3\xB3""d\xC5\xBA",          // 9: "▁łódź" PL
            "\xE2\x96\x81\xD0\xBF\xD1\x80\xD0\xB8\xD0\xB2\xD1\x96\xD1\x82",  // 10: "▁привіт" UK
            "\xD1\x9E",                                         // 11: "ў" BE
            "\xE2\x96\x81",                                     // 12: "▁" neutral
            "123.45",                                           // 13: digits neutral
            "<0x0A>",                                           // 14: byte fallback neutral
            "<blk>",                                            // 15: special neutral
        };
        const uint8_t want[] = {
            ORE_SCRIPT_LATIN_ASCII,  ORE_SCRIPT_LATIN_ASCII,  ORE_SCRIPT_CYR_RU,       ORE_SCRIPT_CYR_RU,
            ORE_SCRIPT_GREEK,        ORE_SCRIPT_GREEK,        ORE_SCRIPT_OTHER_NON_LM, ORE_SCRIPT_OTHER_NON_LM,
            ORE_SCRIPT_OTHER_NON_LM, ORE_SCRIPT_OTHER_NON_LM, ORE_SCRIPT_OTHER_NON_LM, ORE_SCRIPT_OTHER_NON_LM,
            ORE_SCRIPT_NEUTRAL,      ORE_SCRIPT_NEUTRAL,      ORE_SCRIPT_NEUTRAL,      ORE_SCRIPT_NEUTRAL,
        };
        const int n = (int) (sizeof(pieces) / sizeof(pieces[0]));
        uint32_t  lens[16];
        uint8_t   types[16];
        for (int i = 0; i < n; ++i) {
            lens[i]  = (uint32_t) strlen(pieces[i]);
            types[i] = (i == 15) ? 3 : 1;
        }
        ore_vocab v;
        memset(&v, 0, sizeof(v));
        v.n_tokens  = n;
        v.piece     = pieces;
        v.piece_len = lens;
        v.type      = types;
        CHECK(ore_vocab_classify_scripts(&v) == 1 && v.tok_script != NULL, "lm_gate: classify_scripts failed");
        if (v.tok_script) {
            for (int i = 0; i < n; ++i) {
                CHECK(v.tok_script[i] == want[i], "lm_gate: piece[%d]='%s' script=%u want=%u", i, pieces[i],
                      (unsigned) v.tok_script[i], (unsigned) want[i]);
            }
        }
        free(v.tok_script);
    }

    // 2. End-to-end dynamic .orlm script + perplexity gate inside ore_decode_beam().
    enum { NT = 12, BLANK = 11, ND = 2, JN = NT + ND, JH = JN, H = 4, L = 1 };
    const char * pieces[NT] = {
        "\xE2\x96\x81hyv\xC3\xA4",                                           // 0: FI diacritic (OTHER_NON_LM)
        "\xE2\x96\x81on",                                                    // 1: ASCII FI word
        "\xE2\x96\x81in",                                                    // 2: ASCII EN competitor (high LM prob)
        "\xE2\x96\x81\xD0\xBF\xD1\x80\xD0\xB8\xD0\xB2\xD0\xB5\xD1\x82",      // 3: "▁привет" RU
        "\xE2\x96\x81\xD0\xBC\xD0\xB8\xD1\x80",                              // 4: "▁мир" RU (high LM prob after 3)
        "\xE2\x96\x81\xD0\xBC\xD1\x8B\xD1\x80",                              // 5: "▁мыр" RU (low LM prob)
        "\xE2\x96\x81tama",                                                  // 6: ASCII OOD 1 (low LM prob)
        "\xE2\x96\x81koti",                                                  // 7: ASCII OOD 2 (low LM prob)
        "\xE2\x96\x81pieni",                                                 // 8: ASCII OOD 3 (low LM prob)
        "\xE2\x96\x81talo",                                                  // 9: ASCII OOD 4 (low LM prob)
        "\xE2\x96\x81\xCE\xBA\xCE\xB1\xCE\xBB\xCF\x8E\xCF\x82",              // 10: "▁καλώς" EL
        "<blk>",                                                             // 11: blank
    };
    uint32_t lens[NT];
    uint8_t  types[NT];
    for (int i = 0; i < NT; ++i) {
        lens[i]  = (uint32_t) strlen(pieces[i]);
        types[i] = (i == BLANK) ? 3 : 1;
    }

    // Build synthetic .orlm v1: vocab_size=11, ext_vocab=13 (BOS=11, EOS=12), n1=13, n2=1 (3->4), n3=0.
    // Unigram log10_p: tok 2 ("▁in") = -0.2, tok 4 ("▁мир") = -0.5, all OOD/FI tokens = -5.5.
    const uint16_t vocab = 11, ext = 13;
    const uint32_t n1 = 13, n2 = 1, n3 = 0;
    const size_t   sz  = 28u + (size_t) n1 * 8u + (size_t) n2 * 10u;
    uint8_t *      buf = (uint8_t *) calloc(1, sz);
    CHECK(buf != NULL, "lm_gate: alloc failed");
    if (!buf) return;
    memcpy(buf, "ORLM", 4);
    const uint16_t hdr16[4] = { 1, 3, vocab, ext };
    for (int i = 0; i < 4; ++i) memcpy(buf + 4 + i * 2, &hdr16[i], 2);
    const uint32_t hdr32[4] = { n1, n2, n3, 0u };
    for (int i = 0; i < 4; ++i) memcpy(buf + 12 + i * 4, &hdr32[i], 4);
    const float uni_lp[13] = {
        -5.5f, -5.5f, -0.2f, -1.5f, -0.5f, -5.0f, -5.5f, -5.5f, -5.5f, -5.5f, -1.5f, -1.0f, -1.0f
    };
    uint8_t * uni = buf + 28u;
    for (uint32_t i = 0; i < n1; ++i) {
        const uint16_t lp  = ore_f32_to_f16(uni_lp[i]);
        const uint16_t bow = ore_f32_to_f16(0.0f);
        const uint32_t end = (i >= 3) ? 1u : 0u;  // bigram (3 -> 4) belongs to w1=3
        memcpy(uni + i * 8u + 0u, &lp, 2);
        memcpy(uni + i * 8u + 2u, &bow, 2);
        memcpy(uni + i * 8u + 4u, &end, 4);
    }
    uint8_t * bi = uni + (size_t) n1 * 8u;
    {
        const uint16_t tok = 4;
        const uint16_t lp  = ore_f32_to_f16(-0.15f);
        const uint16_t bow = ore_f32_to_f16(0.0f);
        const uint32_t end = 0u;
        memcpy(bi + 0u, &tok, 2);
        memcpy(bi + 2u, &lp, 2);
        memcpy(bi + 4u, &bow, 2);
        memcpy(bi + 6u, &end, 4);
    }

    const char * err = NULL;
    ore_bpe_lm * lm  = ore_bpe_lm_open_bytes(buf, sz, &err);
    CHECK(lm != NULL, "lm_gate: open_bytes failed: %s", err ? err : "?");
    CHECK(lm && ore_bpe_lm_script_mask(lm) == 0x07u, "lm_gate: flags=0 must default to 0x07 (EN|RU|EL)");

    // Build a second LM with flags=0x0F (explicitly covering OTHER_NON_LM).
    const uint32_t flags_all = 0x0Fu;
    memcpy(buf + 24, &flags_all, 4);
    ore_bpe_lm * lm_all = ore_bpe_lm_open_bytes(buf, sz, &err);
    CHECK(lm_all != NULL && ore_bpe_lm_script_mask(lm_all) == 0x0Fu, "lm_gate: flags=0x0F mask mismatch");

    if (lm && lm_all) {
        struct ore_model   m;
        struct ore_session s;
        memset(&m, 0, sizeof(m));
        memset(&s, 0, sizeof(s));
        m.pred_hidden  = H;
        m.pred_layers  = L;
        m.joint_hidden = JH;
        m.joint_n      = JN;
        m.n_token_cls  = NT;
        m.blank_id     = BLANK;
        m.n_dur        = ND;
        m.durations[0] = 0;
        m.durations[1] = 1;
        m.max_symbols  = 4;
        m.vocab.n_tokens  = NT;
        m.vocab.piece     = pieces;
        m.vocab.piece_len = lens;
        m.vocab.type      = types;
        CHECK(ore_vocab_classify_scripts(&m.vocab) == 1, "lm_gate: model script classify failed");

        float * z_embed = (float *) calloc((size_t) NT * H, sizeof(float));
        float * z_wx    = (float *) calloc((size_t) 4 * H * H, sizeof(float));
        float * z_wh    = (float *) calloc((size_t) 4 * H * H, sizeof(float));
        float * z_lb    = (float *) calloc((size_t) 4 * H, sizeof(float));
        float * z_pw    = (float *) calloc((size_t) JH * H, sizeof(float));
        float * z_pb    = (float *) calloc((size_t) JH, sizeof(float));
        float * eye_ow  = (float *) calloc((size_t) JN * JH, sizeof(float));
        float * z_ob    = (float *) calloc((size_t) JN, sizeof(float));
        for (int i = 0; i < JN; ++i) eye_ow[(size_t) i * JH + i] = 1.0f;
        m.embed.f32      = z_embed;
        m.lstm_wx[0].f32 = z_wx;
        m.lstm_wh[0].f32 = z_wh;
        m.lstm_b         = z_lb;
        m.pred_w.f32     = z_pw;
        m.pred_b         = z_pb;
        m.out_w.f32      = eye_ow;
        m.out_b          = z_ob;

        s.m          = &m;
        s.k          = &ore_kernels_generic;
        s.n_threads  = 1;
        s.beam_width = 4;
        ore_session_set_bpe_lm(&s, lm, 0.25f, 0.0f);

        float proj[4 * JH];

        // Case A: Diacritic token 0 ("▁hyvä") triggers TTL=6 muting so frame 1 keeps acoustic winner 1 ("▁on")
        // instead of letting the EN LM overwrite it with 2 ("▁in").
        memset(proj, 0, sizeof(proj));
        proj[0 * JH + 0]      = 10.0f;
        proj[0 * JH + NT + 1] = 10.0f;
        proj[1 * JH + 1]      = 8.20f;  // acoustic winner: Finnish "on"
        proj[1 * JH + 2]      = 8.00f;  // EN LM trap: "in"
        proj[1 * JH + NT + 1] = 10.0f;
        s.dec.ext_enc_proj    = proj;
        CHECK(ore_decode(&s, NULL, 2, ORE_SCAN_NONE), "lm_gate: Case A decode failed");
        CHECK(s.dec.n_raw == 2 && s.dec.raw[0].id == 0 && s.dec.raw[1].id == 1,
              "lm_gate: Case A diacritic TTL must mute EN LM on following FI token; expected [0,1], got n=%d [%d,%d]",
              s.dec.n_raw, s.dec.n_raw > 0 ? s.dec.raw[0].id : -1, s.dec.n_raw > 1 ? s.dec.raw[1].id : -1);

        // Case B: Mid-sentence switch from Finnish ("▁hyvä") to Russian ("▁привет") must INSTANTLY re-arm LM
        // so frame 2 corrects acoustic typo 5 ("▁мыр", 8.20) to 4 ("▁мир", 8.00).
        memset(proj, 0, sizeof(proj));
        proj[0 * JH + 0]      = 10.0f;
        proj[0 * JH + NT + 1] = 10.0f;
        proj[1 * JH + 3]      = 10.0f;  // RU re-arms immediately
        proj[1 * JH + NT + 1] = 10.0f;
        proj[2 * JH + 5]      = 8.20f;  // RU typo
        proj[2 * JH + 4]      = 8.00f;  // RU bigram winner
        proj[2 * JH + NT + 1] = 10.0f;
        CHECK(ore_decode(&s, NULL, 3, ORE_SCAN_NONE), "lm_gate: Case B decode failed");
        CHECK(s.dec.n_raw == 3 && s.dec.raw[0].id == 0 && s.dec.raw[1].id == 3 && s.dec.raw[2].id == 4,
              "lm_gate: Case B RU code-switch must instantly re-arm LM; expected [0,3,4], got n=%d [%d,%d,%d]",
              s.dec.n_raw, s.dec.n_raw > 0 ? s.dec.raw[0].id : -1, s.dec.n_raw > 1 ? s.dec.raw[1].id : -1,
              s.dec.n_raw > 2 ? s.dec.raw[2].id : -1);

        // Case C: Diacritic-free OOD Latin (3 consecutive ASCII tokens 6,7,8 with log10 p_LM = -5.5 => EMA = -4.47 < -4.2)
        // must mute EN LM on frame 3 so acoustic winner 9 ("▁talo", 8.20) is NOT overwritten by 2 ("▁in", 8.00).
        memset(proj, 0, sizeof(proj));
        proj[0 * JH + 6]      = 10.0f;
        proj[0 * JH + NT + 1] = 10.0f;
        proj[1 * JH + 7]      = 10.0f;
        proj[1 * JH + NT + 1] = 10.0f;
        proj[2 * JH + 8]      = 10.0f;
        proj[2 * JH + NT + 1] = 10.0f;
        proj[3 * JH + 9]      = 8.20f;  // OOD winner
        proj[3 * JH + 2]      = 8.00f;  // EN LM trap
        proj[3 * JH + NT + 1] = 10.0f;
        CHECK(ore_decode(&s, NULL, 4, ORE_SCAN_NONE), "lm_gate: Case C decode failed");
        CHECK(s.dec.n_raw == 4 && s.dec.raw[3].id == 9,
              "lm_gate: Case C ASCII perplexity EMA must mute EN LM on diacritic-free OOD; expected tok 9, got %d",
              s.dec.n_raw > 3 ? s.dec.raw[3].id : -1);

        // Case D: An LM declaring flags=0x0F (includes OTHER_NON_LM) stays active on token 0 ("▁hyvä").
        ore_session_set_bpe_lm(&s, lm_all, 0.25f, 0.0f);
        memset(proj, 0, sizeof(proj));
        proj[0 * JH + 0]      = 8.20f;  // low LM prob (-5.5)
        proj[0 * JH + 2]      = 8.00f;  // high LM prob (-0.2)
        proj[0 * JH + NT + 1] = 10.0f;
        CHECK(ore_decode(&s, NULL, 1, ORE_SCAN_NONE), "lm_gate: Case D decode failed");
        CHECK(s.dec.n_raw == 1 && s.dec.raw[0].id == 2,
              "lm_gate: Case D flags=0x0F LM must remain active on OTHER_NON_LM; expected 2, got %d",
              s.dec.n_raw > 0 ? s.dec.raw[0].id : -1);

        ore_session_set_bpe_lm(&s, NULL, 0.0f, 0.0f);
        free(m.vocab.tok_script);
        free(s.dec.pm_slot);
        ore_qact_free(&s.dec.span_qact);
        ore_span_free(&s.dec);
        ore_buf * dbuf[] = { &s.dec.enc_proj, &s.dec.pred_proj, &s.dec.state,       &s.dec.logits,     &s.dec.probs,
                             &s.dec.boosted,  &s.dec.gates,     &s.dec.recur,       &s.dec.act,        &s.dec.x,
                             &s.dec.span_act, &s.dec.span_log,  &s.dec.span_pre_hc, &s.dec.span_pre_p0 };
        for (size_t i = 0; i < sizeof(dbuf) / sizeof(dbuf[0]); ++i) ore_free(dbuf[i]->p);
        free(s.dec.raw);
        free(z_embed); free(z_wx); free(z_wh); free(z_lb);
        free(z_pw); free(z_pb); free(eye_ow); free(z_ob);
    }

    ore_bpe_lm_close(lm_all);
    ore_bpe_lm_close(lm);
    free(buf);

    // 3. Verify lazy batched Q8_0 2-layer LSTM predictor + 16-entry transition cache +
    //    multi-duration forks ({0,1,2,4}) + TurboBias give bit-identical tokens across
    //    1 thread vs 4 threads and generic vs chosen SIMD kernels.
    {
        enum { NT3 = 16, BLK3 = 15, ND3 = 4, JN3 = NT3 + ND3, H3 = 32, L3 = 2, JH3 = 32, T3 = 12 };
        const char * pieces3[NT3] = {
            "\xE2\x96\x81""alpha", "\xE2\x96\x81""beta", "\xE2\x96\x81""gamma", "\xE2\x96\x81""delta",
            "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "zero", "<blk>"
        };
        uint32_t lens3[NT3];
        uint8_t  types3[NT3];
        for (int i = 0; i < NT3; ++i) {
            lens3[i]  = (uint32_t) strlen(pieces3[i]);
            types3[i] = (i == BLK3) ? 3 : 1;
        }
        // Build deterministic Q8_0 matrices for embed, lstm_wx[0..1], lstm_wh[0..1], pred_w, out_w.
        ts_gguf_tensor qt[8];
        int            qcnt = 0;
        ts_add_quant_tensor(qt, &qcnt, "embed", ORE_T_Q8_0, 2, H3, NT3, 0, 0, 11);
        ts_add_quant_tensor(qt, &qcnt, "wx0", ORE_T_Q8_0, 2, H3, 4 * H3, 0, 0, 12);
        ts_add_quant_tensor(qt, &qcnt, "wh0", ORE_T_Q8_0, 2, H3, 4 * H3, 0, 0, 13);
        ts_add_quant_tensor(qt, &qcnt, "wx1", ORE_T_Q8_0, 2, H3, 4 * H3, 0, 0, 14);
        ts_add_quant_tensor(qt, &qcnt, "wh1", ORE_T_Q8_0, 2, H3, 4 * H3, 0, 0, 15);
        ts_add_quant_tensor(qt, &qcnt, "pw", ORE_T_Q8_0, 2, H3, JH3, 0, 0, 16);
        ts_add_quant_tensor(qt, &qcnt, "ow", ORE_T_Q8_0, 2, JH3, JN3, 0, 0, 17);

        struct ore_model m3;
        memset(&m3, 0, sizeof(m3));
        m3.pred_hidden     = H3;
        m3.pred_layers     = L3;
        m3.joint_hidden    = JH3;
        m3.joint_n         = JN3;
        m3.n_token_cls     = NT3;
        m3.blank_id        = BLK3;
        m3.n_dur           = ND3;
        m3.durations[0]    = 0;
        m3.durations[1]    = 1;
        m3.durations[2]    = 2;
        m3.durations[3]    = 4;
        m3.max_symbols     = 4;
        m3.vocab.n_tokens  = NT3;
        m3.vocab.piece     = pieces3;
        m3.vocab.piece_len = lens3;
        m3.vocab.type      = types3;
        CHECK(ore_vocab_classify_scripts(&m3.vocab) == 1, "fast_beam: classify failed");

        float * lb3 = (float *) calloc((size_t) L3 * 4 * H3, sizeof(float));
        float * pb3 = (float *) calloc(JH3, sizeof(float));
        float * ob3 = (float *) calloc(JN3, sizeof(float));
        // Close logits across tokens 0..4 and durations 0..2 force active beam=4 branching + cache reuse.
        ob3[0] = 2.0f; ob3[1] = 1.95f; ob3[2] = 1.90f; ob3[3] = 1.85f; ob3[4] = 1.80f; ob3[BLK3] = 1.75f;
        ob3[NT3 + 0] = 1.0f; ob3[NT3 + 1] = 1.2f; ob3[NT3 + 2] = 1.1f; ob3[NT3 + 3] = 0.2f;
        m3.embed.q80      = (const uint8_t *) qt[0].data;
        m3.lstm_wx[0].q80 = (const uint8_t *) qt[1].data;
        m3.lstm_wh[0].q80 = (const uint8_t *) qt[2].data;
        m3.lstm_wx[1].q80 = (const uint8_t *) qt[3].data;
        m3.lstm_wh[1].q80 = (const uint8_t *) qt[4].data;
        m3.pred_w.q80     = (const uint8_t *) qt[5].data;
        m3.out_w.q80      = (const uint8_t *) qt[6].data;
        m3.lstm_b         = lb3;
        m3.pred_b         = pb3;
        m3.out_b          = ob3;

        float proj3[T3 * JH3];
        for (int t = 0; t < T3; ++t) {
            for (int i = 0; i < JH3; ++i) proj3[t * JH3 + i] = 0.8f * sinf((float) (t * 7 + i * 3) * 0.23f);
        }

        int   ref_n = -1;
        int   ref_ids[64];
        float ref_conf[64];
        const ore_kernels * kt[2] = { &ore_kernels_generic, ore_kernels_pick() };
        const int           th[2] = { 1, 4 };
        for (int pass = 0; pass < 2; ++pass) {
            struct ore_session s3;
            memset(&s3, 0, sizeof(s3));
            s3.m                = &m3;
            s3.k                = kt[pass];
            s3.n_threads        = th[pass];
            s3.pool             = th[pass] > 1 ? ore_pool_new(th[pass]) : NULL;
            s3.beam_width       = 4;
            s3.dec.ext_enc_proj = proj3;
            const char * vocab3[] = { "alpha", "gamma" };
            CHECK(ore_boost_set(&s3, vocab3, 2) == 1, "fast_beam: boost_set failed");
            CHECK(ore_decode(&s3, NULL, T3, ORE_SCAN_NONE) == 1, "fast_beam: Q8_0 beam=4 decode failed");
            CHECK(s3.dec.n_raw > 0 && s3.dec.n_raw <= 64, "fast_beam: expected emitted tokens, got %d", s3.dec.n_raw);
            if (pass == 0) {
                ref_n = s3.dec.n_raw;
                for (int i = 0; i < ref_n; ++i) {
                    ref_ids[i]  = s3.dec.raw[i].id;
                    ref_conf[i] = s3.dec.raw[i].p;
                }
            } else {
                CHECK(s3.dec.n_raw == ref_n, "fast_beam: SIMD/4t token count %d != generic/1t %d", s3.dec.n_raw, ref_n);
                for (int i = 0; i < ORE_MIN(s3.dec.n_raw, ref_n); ++i) {
                    CHECK(s3.dec.raw[i].id == ref_ids[i], "fast_beam: tok[%d] id %d != %d", i, s3.dec.raw[i].id,
                          ref_ids[i]);
                    CHECK(fabsf(s3.dec.raw[i].p - ref_conf[i]) < 1e-4f, "fast_beam: tok[%d] conf %g != %g", i,
                          (double) s3.dec.raw[i].p, (double) ref_conf[i]);
                }
            }
            ore_boost_free(s3.dec.boost);
            free(s3.dec.pm_slot);
            ore_qact_free(&s3.dec.span_qact);
            ore_span_free(&s3.dec);
            ore_buf * dbuf[] = { &s3.dec.enc_proj, &s3.dec.pred_proj, &s3.dec.state,       &s3.dec.logits,
                                 &s3.dec.probs,    &s3.dec.boosted,   &s3.dec.gates,       &s3.dec.recur,
                                 &s3.dec.act,      &s3.dec.x,         &s3.dec.span_act,    &s3.dec.span_log,
                                 &s3.dec.span_pre_hc, &s3.dec.span_pre_p0 };
            for (size_t i = 0; i < sizeof(dbuf) / sizeof(dbuf[0]); ++i) ore_free(dbuf[i]->p);
            free(s3.dec.raw);
            if (s3.pool) ore_pool_free(s3.pool);
        }
        free(m3.vocab.tok_script);
        free(lb3); free(pb3); free(ob3);
        for (int i = 0; i < qcnt; ++i) free(qt[i].data);
    }
}

// Verifies the official transducer inner-step API in ore.h (joint projection
// from a Voice Lock conditioned ore_run, single predictor step, batched joint
// evaluation, piece info, token decoding) without modifying ore_run results.
static void test_joint_inner_step_api(const char * scratch) {
    extern ore_session * ore_session_open_kernels(const ore_model * model, int threads, const char * kernels);
    enum { D = 16, R = 4, NS = 16000 };
    float * clip = (float *) malloc((size_t) NS * sizeof(float));
    CHECK(clip != NULL, "joint_api: clip alloc failed");
    if (!clip) return;
    // Broadband non-tonal signal so ore_run encodes and decodes every frame.
    for (int i = 0; i < NS; ++i) {
        const float env = 0.5f + 0.5f * sinf(2.0f * 3.14159265f * 3.0f * (float) i / 16000.0f);
        clip[i]         = 0.12f * env * rnd_f();
    }

    float w1[R * 256], b1[R], w2[2 * D * R], b2[2 * D], fw[2 * D * 4], fb[2 * D];
    for (int i = 0; i < R * 256; ++i) w1[i] = 0.05f * sinf((float) (i + 1) * 0.13f);
    for (int i = 0; i < R; ++i) b1[i] = 0.1f * (float) (i - 1);
    for (int i = 0; i < 2 * D * R; ++i) w2[i] = 0.15f * cosf((float) (i + 1) * 0.21f);
    for (int i = 0; i < 2 * D; ++i) b2[i] = 0.05f * (float) ((i % 5) - 2);
    for (int i = 0; i < 2 * D * 4; ++i) fw[i] = 0.2f * sinf((float) (i + 1) * 0.37f);
    for (int i = 0; i < 2 * D; ++i) fb[i] = -0.04f + 0.01f * (float) (i % 7);

    const char * err = NULL;
    CHECK(write_synthetic_ts_gguf(scratch, 0, 0, 1, w1, b1, w2, b2, fw, fb, 0), "joint_api: write ts gguf");
    ore_model * m = ore_model_open(scratch, &err);
    CHECK(m != NULL, "joint_api: open failed (%s)", err ? err : "");
    if (!m) {
        free(clip);
        return;
    }

    // 1. Metadata and invalid-argument checks.
    ore_joint_info info;
    CHECK(ore_model_joint_info(NULL, &info) == ORE_ERR_INVALID, "joint_api: NULL model");
    CHECK(ore_model_joint_info(m, NULL) == ORE_ERR_INVALID, "joint_api: NULL info");
    CHECK(ore_model_joint_info(m, &info) == ORE_OK, "joint_api: model_joint_info failed");
    CHECK(info.pred_hidden == m->pred_hidden && info.pred_layers == m->pred_layers &&
              info.joint_hidden == m->joint_hidden && info.joint_n == m->joint_n &&
              info.n_tokens == m->n_token_cls && info.blank_id == m->blank_id &&
              info.n_durations == m->n_dur && info.n_durations > 0,
          "joint_api: joint_info fields mismatch");

    char pbuf[64];
    int  sw = -1, sp = -1;
    CHECK(ore_model_piece_info(NULL, 0, pbuf, sizeof(pbuf), &sw, &sp) == -1, "joint_api: piece_info NULL");
    CHECK(ore_model_piece_info(m, -1, pbuf, sizeof(pbuf), &sw, &sp) == -1, "joint_api: piece_info -1");
    CHECK(ore_model_piece_info(m, info.n_tokens, pbuf, sizeof(pbuf), &sw, &sp) == -1, "joint_api: piece_info OOB");
    CHECK(ore_model_piece_info(m, info.blank_id, pbuf, sizeof(pbuf), &sw, &sp) >= 0 && sp == 1,
          "joint_api: blank piece should be special");

    ore_session * s = ore_session_open_kernels(m, 1, "generic");
    CHECK(s != NULL, "joint_api: session open failed");
    if (s) {
        ore_session_set_marks(s, 0);
        CHECK(ore_session_joint_frames(NULL) == 0 && ore_session_joint_enc(NULL) == NULL &&
                  ore_session_joint_has_speaker_cond(NULL) == 0,
              "joint_api: NULL session accessors");
        CHECK(ore_session_joint_frames(s) == 0 && ore_session_joint_enc(s) == NULL &&
                  ore_session_joint_has_speaker_cond(s) == 0,
              "joint_api: before run must have 0 frames");

        // 2. Run with Voice Lock OFF, capture unconditioned projection.
        CHECK(ore_run(s, clip, NS) == ORE_OK, "joint_api: unconditioned ore_run failed");
        const int     T_off    = ore_session_joint_frames(s);
        const float * proj_off = ore_session_joint_enc(s);
        CHECK(T_off > 0 && proj_off != NULL && ore_session_joint_has_speaker_cond(s) == 0,
              "joint_api: unconditioned projection missing (T=%d)", T_off);
        const size_t proj_bytes = (size_t) T_off * (size_t) info.joint_hidden * sizeof(float);
        float *      saved_off  = proj_off ? (float *) malloc(proj_bytes) : NULL;
        CHECK(saved_off != NULL, "joint_api: cannot snapshot unconditioned projection");
        if (saved_off) memcpy(saved_off, proj_off, proj_bytes);

        // 3. Run with Voice Lock ON: projection must reflect Voice Lock conditioning.
        float emb[256];
        for (int i = 0; i < 256; ++i) emb[i] = sinf((float) (i + 1) * 0.17f);
        float fddt[32 * 4];
        for (int t = 0; t < 32; ++t) {
            fddt[t * 4 + 0] = 0.6f;
            fddt[t * 4 + 1] = -0.3f;
            fddt[t * 4 + 2] = 0.2f;
            fddt[t * 4 + 3] = 1.0f;
        }
        CHECK(ore_session_set_speaker_cond(s, emb, fddt, 32) == (int) ORE_OK, "joint_api: set speaker cond failed");
        ts_dump_capture locked = { 0 };
        s->dump      = ts_capture_dump;
        s->dump_user = &locked;
        CHECK(ore_run(s, clip, NS) == ORE_OK, "joint_api: voice-locked ore_run failed");
        s->dump      = NULL;
        s->dump_user = NULL;
        const int     T_on    = ore_session_joint_frames(s);
        const float * proj_on = ore_session_joint_enc(s);
        CHECK(T_on == T_off && proj_on != NULL && ore_session_joint_has_speaker_cond(s) == 1,
              "joint_api: voice-locked projection missing or flag wrong (T=%d, cond=%d)", T_on,
              ore_session_joint_has_speaker_cond(s));
        // The fixture projects the first channels of this pass's final encoder output verbatim.
        CHECK(locked.final_T == T_on && T_on > 0, "joint_api: missing locked encoder frames");
        if (proj_on && locked.final_T == T_on) {
            const size_t width = (size_t) info.joint_hidden;
            for (int t = 0; t < T_on; ++t) {
                CHECK(memcmp(proj_on + t * width, locked.final_out + t * D, width * sizeof(float)) == 0,
                      "joint_api: frame %d differs from the locked encoder output", t);
            }
        }
        if (saved_off && proj_on && T_on == T_off) {
            CHECK(memcmp(saved_off, proj_on, proj_bytes) != 0,
                  "joint_api: voice-locked joint projection matched unconditioned pass");
        }

        // Snapshot ore_run result before calling inner-step APIs.
        char    text_before[512];
        snprintf(text_before, sizeof(text_before), "%s", ore_text(s));
        const int n_tok_before = ore_token_count(s);
        int32_t   tok_before[256];
        for (int i = 0; i < n_tok_before && i < 256; ++i) {
            ore_token tk;
            ore_token_at(s, i, &tk);
            tok_before[i] = tk.id;
        }

        // 4. Replay greedy TDT decode using ONLY the public ore.h inner-step API.
        const size_t hc_dim = (size_t) 2 * (size_t) info.pred_layers * (size_t) info.pred_hidden;
        float *      cur    = (float *) calloc(hc_dim, sizeof(float));
        float *      nxt    = (float *) calloc(hc_dim, sizeof(float));
        float *      pred   = (float *) calloc((size_t) info.joint_hidden, sizeof(float));
        float *      logits = (float *) calloc((size_t) info.joint_n, sizeof(float));
        int32_t      replay_ids[256];
        int          n_replay = 0;

        CHECK(ore_session_pred_step(NULL, NULL, -1, nxt, pred) == ORE_ERR_INVALID, "joint_api: pred_step NULL");
        CHECK(ore_session_pred_step(s, NULL, info.n_tokens, nxt, pred) == ORE_ERR_INVALID,
              "joint_api: pred_step OOB tok");
        CHECK(ore_session_joint_eval(NULL, proj_on, pred, 1, logits) == ORE_ERR_INVALID, "joint_api: joint_eval NULL");
        CHECK(ore_session_joint_eval(s, proj_on, pred, -1, logits) == ORE_ERR_INVALID, "joint_api: joint_eval neg");
        CHECK(ore_session_joint_eval(s, proj_on, NULL, 0, NULL) == ORE_OK, "joint_api: joint_eval zero");

        int     t = 0, still = 0, last = -1, dirty = 1;
        int64_t left = (int64_t) m->max_symbols * T_on;
        while (t < T_on && left > 0) {
            if (dirty) {
                CHECK(ore_session_pred_step(s, last < 0 ? NULL : cur, last, nxt, pred) == ORE_OK,
                      "joint_api: pred_step failed");
                dirty = 0;
            }
            CHECK(ore_session_joint_eval(s, proj_on + (size_t) t * (size_t) info.joint_hidden, pred, 1, logits) ==
                      ORE_OK,
                  "joint_api: joint_eval failed");
            int k = 0;
            for (int i = 1; i < info.n_tokens; ++i) {
                if (logits[i] > logits[k]) k = i;
            }
            int di = 0;
            for (int i = 1; i < info.n_durations; ++i) {
                if (logits[info.n_tokens + i] > logits[info.n_tokens + di]) di = i;
            }
            const int dur = info.durations[di];
            CHECK(k == still && dur == still, "joint_api: frame %d symbol %d got id=%d duration=%d", t, still, k, dur);
            if (k != info.blank_id) {
                if (n_replay < 256) replay_ids[n_replay++] = (int32_t) k;
                last      = k;
                float * q = cur;
                cur       = nxt;
                nxt       = q;
                dirty     = 1;
            }
            if (dur != 0 || k == info.blank_id || ++still >= m->max_symbols) {
                t += dur != 0 ? dur : 1;
                still = 0;
            }
            --left;
        }

        CHECK(n_replay == 2 * T_on, "joint_api: expected two tokens per frame, got %d for %d frames", n_replay, T_on);

        // Compare public-API replay token-for-token against ore_decode on the same
        // Voice Lock projection (using a separate session so `s` is untouched).
        ore_session * s_ref = ore_session_open_kernels(m, 1, "generic");
        CHECK(s_ref != NULL, "joint_api: ref session open failed");
        if (s_ref) {
            s_ref->dec.ext_enc_proj = proj_on;
            CHECK(ore_decode(s_ref, NULL, T_on, ORE_SCAN_NONE) == 1, "joint_api: ref ore_decode failed");
            CHECK(n_replay == s_ref->dec.n_raw, "joint_api: replay token count %d != ore_decode %d", n_replay,
                  s_ref->dec.n_raw);
            for (int i = 0; i < ORE_MIN(n_replay, s_ref->dec.n_raw) && i < 256; ++i) {
                CHECK(replay_ids[i] == s_ref->dec.raw[i].id, "joint_api: replay tok[%d] %d != %d", i, replay_ids[i],
                      s_ref->dec.raw[i].id);
                CHECK(s_ref->dec.raw[i].step == i / 2 && s_ref->dec.raw[i].duration == i % 2,
                      "joint_api: ore_decode tok[%d] step=%d duration=%d", i, s_ref->dec.raw[i].step,
                      s_ref->dec.raw[i].duration);
            }
            s_ref->dec.ext_enc_proj = NULL;
            ore_session_close(s_ref);
        }
        char decoded[512];
        const int dlen = ore_model_decode_tokens(m, replay_ids, n_replay, decoded, sizeof(decoded));
        CHECK(dlen >= 0, "joint_api: decode_tokens failed");

        // 5. Verify inner-step calls left session result & cached projection unchanged.
        CHECK(strcmp(ore_text(s), text_before) == 0, "joint_api: ore_text mutated");
        CHECK(ore_token_count(s) == n_tok_before, "joint_api: ore_token_count mutated");
        for (int i = 0; i < n_tok_before && i < 256; ++i) {
            ore_token tk;
            ore_token_at(s, i, &tk);
            CHECK(tk.id == tok_before[i], "joint_api: ore_token_at[%d] mutated", i);
        }
        CHECK(ore_session_joint_frames(s) == T_on && ore_session_joint_enc(s) == proj_on &&
                  ore_session_joint_has_speaker_cond(s) == 1,
              "joint_api: cached projection mutated");

        // Re-running ore_run after inner-step calls produces byte-identical output.
        CHECK(ore_run(s, clip, NS) == ORE_OK, "joint_api: second ore_run failed");
        CHECK(strcmp(ore_text(s), text_before) == 0 && ore_token_count(s) == n_tok_before,
              "joint_api: ore_run changed after inner-step calls");

        // 6. Batched ore_session_joint_eval with n_pred = 10 (> 8 chunk size) matches n_pred = 1 bit-for-bit.
        enum { N_BATCH = 10 };
        float * batch_pred = (float *) malloc((size_t) N_BATCH * (size_t) info.joint_hidden * sizeof(float));
        float * batch_log  = (float *) malloc((size_t) N_BATCH * (size_t) info.joint_n * sizeof(float));
        float * one_log    = (float *) malloc((size_t) info.joint_n * sizeof(float));
        if (batch_pred && batch_log && one_log && proj_on) {
            for (int p = 0; p < N_BATCH * info.joint_hidden; ++p) {
                batch_pred[p] = 0.4f * cosf((float) (p + 1) * 0.19f);
            }
            CHECK(ore_session_joint_eval(s, proj_on, batch_pred, N_BATCH, batch_log) == ORE_OK,
                  "joint_api: batched joint_eval failed");
            int mismatch = 0;
            for (int p = 0; p < N_BATCH; ++p) {
                CHECK(ore_session_joint_eval(s, proj_on, batch_pred + (size_t) p * (size_t) info.joint_hidden, 1,
                                             one_log) == ORE_OK,
                      "joint_api: single joint_eval[%d] failed", p);
                if (memcmp(batch_log + (size_t) p * (size_t) info.joint_n, one_log,
                           (size_t) info.joint_n * sizeof(float)) != 0) {
                    ++mismatch;
                }
            }
            CHECK(mismatch == 0, "joint_api: batched F32 joint_eval differed from single (%d rows)", mismatch);
        }
        free(batch_pred);
        free(batch_log);
        free(one_log);

        // Trim clears cached joint projection.
        ore_session_trim(s);
        CHECK(ore_session_joint_frames(s) == 0 && ore_session_joint_enc(s) == NULL &&
                  ore_session_joint_has_speaker_cond(s) == 0,
              "joint_api: trim did not clear cached projection");

        free(cur);
        free(nxt);
        free(pred);
        free(logits);
        free(saved_off);
        ore_session_close(s);
    }
    ore_model_close(m);
    remove(scratch);
    free(clip);

    // 7. Also verify Q8_0 batched ore_session_joint_eval (n_pred = 10 > 8) + multi-token greedy parity.
    {
        enum { Hq = 32, Lq = 1, JHq = 32, NTq = 8, NDq = 4, JNq = NTq + NDq, BLKq = 7, Tq = 4, N_BATCH = 10 };
        const char * qpieces[NTq] = { "▁the", "▁cat", "▁bat", "▁sat", "s", "▁on", "▁mat", "<blank>" };
        uint32_t     qlens[NTq];
        uint8_t      qtypes[NTq];
        for (int i = 0; i < NTq; ++i) {
            qlens[i]  = (uint32_t) strlen(qpieces[i]);
            qtypes[i] = i == BLKq ? 3 : 1;
        }
        ts_gguf_tensor qt[5];
        int            qcnt = 0;
        ts_add_quant_tensor(qt, &qcnt, "embed", ORE_T_Q8_0, 2, Hq, NTq, 0, 0, 31);
        ts_add_quant_tensor(qt, &qcnt, "wx0", ORE_T_Q8_0, 2, Hq, 4 * Hq, 0, 0, 32);
        ts_add_quant_tensor(qt, &qcnt, "wh0", ORE_T_Q8_0, 2, Hq, 4 * Hq, 0, 0, 33);
        ts_add_quant_tensor(qt, &qcnt, "pw", ORE_T_Q8_0, 2, Hq, JHq, 0, 0, 34);
        ts_add_quant_tensor(qt, &qcnt, "ow", ORE_T_Q8_0, 2, JHq, JNq, 0, 0, 35);

        struct ore_model mq;
        memset(&mq, 0, sizeof(mq));
        mq.pred_hidden     = Hq;
        mq.pred_layers     = Lq;
        mq.joint_hidden    = JHq;
        mq.joint_n         = JNq;
        mq.n_token_cls     = NTq;
        mq.blank_id        = BLKq;
        mq.n_dur           = NDq;
        mq.durations[0]    = 0;
        mq.durations[1]    = 1;
        mq.durations[2]    = 2;
        mq.durations[3]    = 4;
        mq.max_symbols     = 4;
        mq.vocab.n_tokens  = NTq;
        mq.vocab.piece     = qpieces;
        mq.vocab.piece_len = qlens;
        mq.vocab.type      = qtypes;
        mq.vocab.unk_id    = -1;

        float lb[4 * Hq], pb[JHq], ob[JNq];
        memset(lb, 0, sizeof(lb));
        memset(pb, 0, sizeof(pb));
        memset(ob, 0, sizeof(ob));
        ob[0] = 2.0f; ob[1] = 1.9f; ob[2] = 1.8f; ob[4] = 1.7f; ob[BLKq] = -1.0f;
        ob[NTq + 1] = 2.0f;
        mq.embed.q80      = (const uint8_t *) qt[0].data;
        mq.lstm_wx[0].q80 = (const uint8_t *) qt[1].data;
        mq.lstm_wh[0].q80 = (const uint8_t *) qt[2].data;
        mq.pred_w.q80     = (const uint8_t *) qt[3].data;
        mq.out_w.q80      = (const uint8_t *) qt[4].data;
        mq.lstm_b         = lb;
        mq.pred_b         = pb;
        mq.out_b          = ob;

        float qproj[Tq * JHq];
        for (int i = 0; i < Tq * JHq; ++i) qproj[i] = 0.6f * sinf((float) (i + 1) * 0.27f);

        struct ore_session sq;
        memset(&sq, 0, sizeof(sq));
        sq.m                = &mq;
        sq.k                = ore_kernels_pick();
        sq.n_threads        = 1;
        sq.beam_width       = 1;
        sq.has_owner        = 1;
        sq.dec.ext_enc_proj = qproj;

        CHECK(ore_decode(&sq, NULL, Tq, ORE_SCAN_NONE) == 1 && sq.dec.n_raw > 0, "joint_api: Q8_0 decode failed");
        CHECK(ore_session_joint_frames(&sq) == Tq && ore_session_joint_enc(&sq) == qproj &&
                  ore_session_joint_has_speaker_cond(&sq) == 1,
              "joint_api: Q8_0 cached projection mismatch");

        float cur[2 * Lq * Hq], nxt[2 * Lq * Hq], pred[JHq], lg[JNq];
        memset(cur, 0, sizeof(cur));
        int     t = 0, still = 0, last = -1, dirty = 1, n_rep = 0;
        int32_t rep[32];
        while (t < Tq && n_rep < 32) {
            if (dirty) {
                CHECK(ore_session_pred_step(&sq, last < 0 ? NULL : cur, last, nxt, pred) == ORE_OK,
                      "joint_api: Q8_0 pred_step");
                dirty = 0;
            }
            CHECK(ore_session_joint_eval(&sq, qproj + (size_t) t * JHq, pred, 1, lg) == ORE_OK,
                  "joint_api: Q8_0 joint_eval");
            int k = 0;
            for (int i = 1; i < NTq; ++i) {
                if (lg[i] > lg[k]) k = i;
            }
            int di = 0;
            for (int i = 1; i < NDq; ++i) {
                if (lg[NTq + i] > lg[NTq + di]) di = i;
            }
            const int dur = mq.durations[di];
            if (k != BLKq) {
                rep[n_rep++] = (int32_t) k;
                last         = k;
                memcpy(cur, nxt, sizeof(cur));
                dirty = 1;
            }
            if (dur != 0 || k == BLKq || ++still >= mq.max_symbols) {
                t += dur != 0 ? dur : 1;
                still = 0;
            }
        }
        CHECK(n_rep == sq.dec.n_raw, "joint_api: Q8_0 replay count %d != %d", n_rep, sq.dec.n_raw);
        for (int i = 0; i < ORE_MIN(n_rep, sq.dec.n_raw); ++i) {
            CHECK(rep[i] == sq.dec.raw[i].id, "joint_api: Q8_0 replay[%d] %d != %d", i, rep[i], sq.dec.raw[i].id);
        }

        // Verify batched Q8_0 joint_eval (N_BATCH = 10 > 8) matches single calls closely.
        float bp[N_BATCH * JHq], bl[N_BATCH * JNq], ol[JNq];
        for (int i = 0; i < N_BATCH * JHq; ++i) bp[i] = 0.5f * cosf((float) (i + 3) * 0.17f);
        CHECK(ore_session_joint_eval(&sq, qproj, bp, N_BATCH, bl) == ORE_OK, "joint_api: Q8_0 batched joint_eval");
        float max_diff = 0.0f;
        for (int p = 0; p < N_BATCH; ++p) {
            CHECK(ore_session_joint_eval(&sq, qproj, bp + p * JHq, 1, ol) == ORE_OK, "joint_api: Q8_0 single[%d]", p);
            for (int j = 0; j < JNq; ++j) {
                const float df = fabsf(bl[p * JNq + j] - ol[j]);
                if (df > max_diff) max_diff = df;
            }
        }
        CHECK(max_diff < 1e-4f, "joint_api: Q8_0 batched vs single max_diff=%g", (double) max_diff);

        // Verify piece_info and decode_tokens on non-special and word-start tokens.
        char   tbuf[64];
        int    tsw = -1, tsp = -1;
        CHECK(ore_model_piece_info(&mq, 0, tbuf, sizeof(tbuf), &tsw, &tsp) == 4 && strcmp(tbuf, " the") == 0 &&
                  tsw == 1 && tsp == 0,
              "joint_api: piece_info(0) mismatch (%s sw=%d sp=%d)", tbuf, tsw, tsp);
        CHECK(ore_model_piece_info(&mq, 4, tbuf, sizeof(tbuf), &tsw, &tsp) == 1 && strcmp(tbuf, "s") == 0 &&
                  tsw == 0 && tsp == 0,
              "joint_api: piece_info(4) mismatch");
        int32_t seq[4] = { 0, 1, 4, BLKq };
        CHECK(ore_model_decode_tokens(&mq, seq, 4, tbuf, sizeof(tbuf)) == 9 && strcmp(tbuf, " the cats") == 0,
              "joint_api: decode_tokens mismatch (%s)", tbuf);

        ore_buf * dbuf[] = { &sq.dec.enc_proj, &sq.dec.pred_proj, &sq.dec.state,    &sq.dec.logits,
                             &sq.dec.probs,    &sq.dec.boosted,   &sq.dec.gates,    &sq.dec.recur,
                             &sq.dec.act,      &sq.dec.x };
        for (size_t i = 0; i < sizeof(dbuf) / sizeof(dbuf[0]); ++i) ore_free(dbuf[i]->p);
        free(sq.dec.raw);
        for (int i = 0; i < qcnt; ++i) free(qt[i].data);
    }
}

static void test_speed_probe(void) {
    CHECK(ore_probe_speed(1, 100, NULL) == ORE_ERR_INVALID, "probe NULL out must fail");
    ore_speed_probe p1;
    CHECK(ore_probe_speed(1, 120, &p1) == ORE_OK, "probe 1t failed");
    CHECK(p1.kernels != NULL && strcmp(p1.kernels, ore_processor_kernels()) == 0,
          "probe kernels mismatch");
    CHECK(p1.logical_cpus >= 1 && p1.threads == 1, "probe 1t thread count wrong");
    CHECK(p1.cleaner_gops > 0.0 && isfinite(p1.cleaner_gops), "probe cleaner_gops invalid");
    CHECK(p1.english_gops > 0.0 && isfinite(p1.english_gops), "probe english_gops invalid");
    CHECK(p1.russian_gops > 0.0 && isfinite(p1.russian_gops), "probe russian_gops invalid");
    CHECK(p1.elapsed_ms > 0.0 && p1.elapsed_ms < 2000.0, "probe elapsed_ms out of bounds: %.1f", p1.elapsed_ms);

    ore_speed_probe p2;
    CHECK(ore_probe_speed(2, 120, &p2) == ORE_OK, "probe 2t failed");
    CHECK(p2.threads == 2 && p2.cleaner_gops > 0.0 && p2.english_gops > 0.0 && p2.russian_gops > 0.0,
          "probe 2t invalid");
}

int main(int argc, char ** argv) {
    const char * scratch = argc > 1 ? argv[1] : "ore-selftest.gguf";
    test_half();
    test_quantize_vec_q80_nonfinite();
    test_fused();
    test_exp();
    test_greek_final_sigma();
    test_letters_the_alphabet_lacks();
    test_clip_acoustics();
    test_pure_tone_and_vad_islands();
    test_blank_recovery_policy();
    const char * names[] = { "generic", "neon", "avx512", "avx512+avx2", "avxvnni", "avx2", "sse" };
    printf("kernel tables:");
    for (size_t i = 0; i < sizeof(names) / sizeof(names[0]); ++i) {
        const ore_kernels * k = ore_kernels_named(names[i]);
        if (!k) continue;
        printf(" %s", k->name);
        test_kernels(k);
    }
    printf("; chosen: %s\n", ore_kernels_pick()->name);
    test_speed_probe();
    test_threads();
    test_gguf(scratch);
    test_mel();
    test_short_clip_rescan();
    test_decoder_lstm_and_prewarm();
    test_boost_beam_and_span_score();
    test_languages();
    test_beam_and_trie_fixes();
    test_marks();
    test_marks_russian();
    test_marks_numbers();
    test_usual_spelling();
    test_taught();
    test_spelling_digits();
    test_vad_api();
    test_stray_letters();
    test_crossing_out();
    test_asking();
    test_listening_again();
    test_speaker();
    test_ts_fastconformer(scratch);
    test_speaker_parity_and_longform_fixes(scratch);
    test_bpe_lm_and_alsd_fusion(scratch);
    test_fast_beam_and_dynamic_lm_gate();
    test_42l_mixed_quant_and_ts(scratch);
    test_joint_inner_step_api(scratch);
    if (failures) {
        printf("%d failures\n", failures);
        return 1;
    }
    printf("ok\n");
    return 0;
}
