// test_cleaner.c - checks ore_cleaner with small made-up weights.
//
//   test_cleaner [SCRATCH_FILE]
//
// Covers CLEANER1 and CLEANER8 formats, broken and overflowing files,
// 0 / 511 / 512 sample boundaries, streaming vs one-shot equivalence for the
// same piece length, ten-minute streaming takes, concurrent takes sharing one
// cleaner, and leak-free cleanup on every allocation failure path.
#if defined(_MSC_VER) && !defined(_CRT_SECURE_NO_WARNINGS)
#define _CRT_SECURE_NO_WARNINGS
#endif
#include <limits.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if defined(_WIN32)
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
static CRITICAL_SECTION g_alloc_mu;
static void             alloc_mu_init(void) { InitializeCriticalSection(&g_alloc_mu); }
static void             alloc_mu_lock(void) { EnterCriticalSection(&g_alloc_mu); }
static void             alloc_mu_unlock(void) { LeaveCriticalSection(&g_alloc_mu); }
#else
#include <pthread.h>
static pthread_mutex_t g_alloc_mu = PTHREAD_MUTEX_INITIALIZER;
static void            alloc_mu_init(void) {}
static void            alloc_mu_lock(void) { pthread_mutex_lock(&g_alloc_mu); }
static void            alloc_mu_unlock(void) { pthread_mutex_unlock(&g_alloc_mu); }
#endif

// Tracked and fault-injectable allocator wired into ore_cleaner.c via macros.
static long g_refuse_at   = -1;
static long g_asked       = 0;
static long g_live_allocs = 0;

static int alloc_should_fail(void) {
    const long id = g_asked++;
    return g_refuse_at >= 0 && id == g_refuse_at;
}

static void * test_cl_malloc(size_t sz) {
    alloc_mu_lock();
    if (alloc_should_fail()) {
        alloc_mu_unlock();
        return NULL;
    }
    void * p = malloc(sz ? sz : 1u);
    if (p) ++g_live_allocs;
    alloc_mu_unlock();
    return p;
}

static void * test_cl_calloc(size_t n, size_t sz) {
    alloc_mu_lock();
    if (alloc_should_fail()) {
        alloc_mu_unlock();
        return NULL;
    }
    void * p = calloc(n ? n : 1u, sz ? sz : 1u);
    if (p) ++g_live_allocs;
    alloc_mu_unlock();
    return p;
}

static void * test_cl_realloc(void * p, size_t sz) {
    alloc_mu_lock();
    if (alloc_should_fail()) {
        alloc_mu_unlock();
        return NULL;
    }
    void * next = realloc(p, sz ? sz : 1u);
    if (next && !p) ++g_live_allocs;
    alloc_mu_unlock();
    return next;
}

static void test_cl_free(void * p) {
    if (!p) return;
    alloc_mu_lock();
    --g_live_allocs;
    alloc_mu_unlock();
    free(p);
}

#define ORE_CLEANER_MALLOC(sz)     test_cl_malloc(sz)
#define ORE_CLEANER_CALLOC(n, sz)  test_cl_calloc(n, sz)
#define ORE_CLEANER_REALLOC(p, sz) test_cl_realloc(p, sz)
#define ORE_CLEANER_FREE(p)        test_cl_free(p)

#include "../src/ore_cleaner.c"

#undef ORE_CLEANER_MALLOC
#undef ORE_CLEANER_CALLOC
#undef ORE_CLEANER_REALLOC
#undef ORE_CLEANER_FREE

static int g_failures = 0;
#define CHECK(cond, ...)                                                     \
    do {                                                                     \
        if (!(cond)) {                                                       \
            fprintf(stderr, "FAILED [%s:%d]: ", __FILE__, __LINE__);         \
            fprintf(stderr, __VA_ARGS__);                                    \
            fprintf(stderr, "\n");                                           \
            ++g_failures;                                                    \
        }                                                                    \
    } while (0)

static long live_allocs(void) {
    alloc_mu_lock();
    const long v = g_live_allocs;
    alloc_mu_unlock();
    return v;
}

static uint32_t g_rng = 0x13579bdfu;
static float    rnd_f(void) {
    g_rng = g_rng * 1664525u + 1013904223u;
    return ((float) (g_rng >> 8) / 8388608.0f) - 1.0f;
}

// ---- synthetic weight file builder -----------------------------------------

typedef struct {
    FILE *   f;
    int      small;
    size_t   floats;
    int      ok;
    int      inject_nan;
    size_t   nan_at_tensor;
    size_t   tensor_idx;
} writer_t;

static void write_tensor(writer_t * w, size_t k, float scale_amp) {
    if (!w->ok) return;
    const size_t tidx = w->tensor_idx++;
    w->floats        += k;
    const int packed  = w->small && k >= 4096u;
    float *   vals    = (float *) malloc(k * sizeof(float));
    if (!vals) {
        w->ok = 0;
        return;
    }
    for (size_t i = 0; i < k; ++i) vals[i] = rnd_f() * scale_amp;
    if (w->inject_nan && tidx == w->nan_at_tensor) vals[0] = NAN;

    if (!packed) {
        if (fwrite(vals, sizeof(float), k, w->f) != k) w->ok = 0;
    } else {
        for (size_t i = 0; i < k && w->ok; i += 32u) {
            const size_t end = i + 32u < k ? i + 32u : k;
            float        mx  = 0.0f;
            for (size_t j = i; j < end; ++j) {
                const float a = fabsf(vals[j]);
                if (a > mx) mx = a;
            }
            float sc = mx / 127.0f;
            if (sc < 1e-30f) sc = 1e-30f;
            if (w->inject_nan && tidx == w->nan_at_tensor && i == 0) sc = NAN;
            if (fwrite(&sc, 4u, 1u, w->f) != 1u) {
                w->ok = 0;
                break;
            }
            uint8_t qbuf[32];
            for (size_t j = i; j < end; ++j) {
                float r = vals[j] / sc;
                if (r > 127.0f) r = 127.0f;
                if (r < -127.0f) r = -127.0f;
                int8_t q = (int8_t) llround((double) r);
                memcpy(&qbuf[j - i], &q, 1u);
            }
            if (fwrite(qbuf, 1u, end - i, w->f) != end - i) w->ok = 0;
        }
    }
    free(vals);
}

static void write_step(writer_t * w, size_t from, size_t to, int norm) {
    write_tensor(w, from * to, 0.05f);
    write_tensor(w, to, 0.02f);
    if (norm) {
        write_tensor(w, to, 0.5f);
        write_tensor(w, to, 0.02f);
    }
}

static int write_model_file(
    const char *              path,
    const ore_cleaner_shape * sh,
    const int32_t *           widths,
    int                       small,
    int                       with_voice,
    uint32_t                  seed,
    int                       inject_nan,
    size_t                    nan_tensor) {
    g_rng = seed;
    ore_cleaner dummy;
    memset(&dummy, 0, sizeof(dummy));
    dummy.sh = *sh;
    for (int i = 0; i < sh->bands; ++i) dummy.width[i] = widths[i];
    cl_reader dry;
    memset(&dry, 0, sizeof(dry));
    dry.small = small;
    dry.dry   = 1;
    cl_walk_separator(&dummy, &dry);
    if (with_voice) cl_walk_voice(&dummy, &dry);
    const int32_t total_n = (int32_t) dry.floats;

    FILE * f = fopen(path, "wb");
    if (!f) return 0;
    const char * magic = small ? "CLEANER8" : "CLEANER1";
    int          ok    = fwrite(magic, 1u, 8u, f) == 8u &&
                         fwrite(&total_n, 4u, 1u, f) == 1u &&
                         fwrite(widths, 4u, (size_t) sh->bands, f) == (size_t) sh->bands;

    writer_t w = { f, small, 0u, ok, inject_nan, nan_tensor, 0u };
    const size_t W = (size_t) sh->width_dim;
    const size_t H = (size_t) sh->hidden;
    const size_t M = (size_t) sh->mask;
    const size_t O = (size_t) sh->owner_dim;

    for (int i = 0; i < sh->bands; ++i) {
        const size_t bw = 2u * (size_t) widths[i];
        write_tensor(&w, bw, 0.5f);
        write_tensor(&w, bw, 0.05f);
        write_tensor(&w, bw * W, 0.05f);
        write_tensor(&w, W, 0.02f);
    }
    write_tensor(&w, O * W, 0.05f);
    write_tensor(&w, W, 0.02f);

    for (int l = 0; l < sh->layers; ++l) {
        for (int k = 0; k < 2; ++k) {
            write_tensor(&w, W, 0.5f);
            write_tensor(&w, W, 0.02f);
            for (int d = 0; d < 2; ++d) {
                write_tensor(&w, W * 4u * H, 0.04f);
                write_tensor(&w, H * 4u * H, 0.04f);
                write_tensor(&w, 4u * H, 0.02f);
            }
            write_tensor(&w, 2u * H * W, 0.04f);
            write_tensor(&w, W, 0.02f);
        }
    }
    for (int i = 0; i < sh->bands; ++i) {
        const size_t bw = 4u * (size_t) widths[i];
        write_tensor(&w, W, 0.5f);
        write_tensor(&w, W, 0.02f);
        write_tensor(&w, W * M, 0.04f);
        write_tensor(&w, M, 0.02f);
        write_tensor(&w, M * M, 0.04f);
        write_tensor(&w, M, 0.02f);
        write_tensor(&w, M * bw, 0.04f);
        write_tensor(&w, bw, 0.02f);
    }
    if (with_voice) {
        const size_t wide   = (size_t) sh->wide;
        const size_t narrow = wide / (size_t) CL_PARTS;
        const size_t sq     = (size_t) sh->squeeze;
        const size_t tall   = 3u * wide;
        write_tensor(&w, CL_FRAME, 0.5f);
        write_tensor(&w, (size_t) CL_BINS * (size_t) CL_MEL, 0.02f);
        write_step(&w, 5u * (size_t) CL_MEL, wide, 1);
        for (int i = 0; i < 3; ++i) {
            write_step(&w, wide, wide, 1);
            for (int j = 0; j < CL_PARTS - 1; ++j) write_step(&w, 3u * narrow, narrow, 1);
            write_step(&w, wide, wide, 1);
            write_tensor(&w, wide * sq, 0.05f);
            write_tensor(&w, sq, 0.02f);
            write_tensor(&w, sq * wide, 0.05f);
            write_tensor(&w, wide, 0.02f);
        }
        write_step(&w, tall, tall, 0);
        write_tensor(&w, 3u * tall * sq, 0.04f);
        write_tensor(&w, sq, 0.02f);
        write_tensor(&w, sq * tall, 0.04f);
        write_tensor(&w, tall, 0.02f);
        write_tensor(&w, 2u * tall, 0.5f);
        write_tensor(&w, 2u * tall, 0.02f);
        write_tensor(&w, 2u * tall * O, 0.05f);
        write_tensor(&w, O, 0.02f);
    }
    fclose(f);
    return w.ok && w.floats == (size_t) total_n;
}

static void fill_signal(float * buf, int n, float f0, float jump_after_sec) {
    for (int i = 0; i < n; ++i) {
        const float t   = (float) i / (float) ORE_CLEANER_SAMPLE_RATE;
        const float amp = (jump_after_sec > 0.0f && t >= jump_after_sec) ? 0.85f : 0.18f;
        buf[i]          = amp * (0.65f * sinf(2.0f * (float) CL_PI * f0 * t) +
                                 0.35f * sinf(2.0f * (float) CL_PI * (2.3f * f0) * t));
    }
}

static int all_finite(const float * x, int n) {
    for (int i = 0; i < n; ++i) {
        if (!isfinite(x[i])) return 0;
    }
    return 1;
}

static float max_abs_diff(const float * a, const float * b, int n) {
    float mx = 0.0f;
    for (int i = 0; i < n; ++i) {
        const float d = fabsf(a[i] - b[i]);
        if (d > mx) mx = d;
    }
    return mx;
}

// ---- test 1: broken & overflowing files ------------------------------------

static void write_bytes(FILE * f, const void * p, size_t n) {
    CHECK(fwrite(p, 1u, n, f) == n, "fwrite failed");
}

static void test_broken_files(const char * scratch, const ore_cleaner_shape * sh, const int32_t * widths) {
    CHECK(ore_cleaner_open(NULL) == NULL, "NULL path must fail");
    CHECK(ore_cleaner_open("") == NULL, "empty path must fail");
    CHECK(ore_cleaner_open("/nonexistent/path/cleaner.bin") == NULL, "missing file must fail");
    CHECK(ore_cleaner_open(".") == NULL, "directory path must fail");

    // Empty file.
    {
        FILE * f = fopen(scratch, "wb");
        if (f) fclose(f);
        CHECK(ore_cleaner_open(scratch) == NULL, "empty file must fail");
    }

    // Wrong magic.
    {
        FILE * f = fopen(scratch, "wb");
        if (f) {
            write_bytes(f, "CLEANER2", 8u);
            int32_t n = 100;
            write_bytes(f, &n, 4u);
            write_bytes(f, widths, (size_t) sh->bands * 4u);
            fclose(f);
        }
        CHECK(ore_cleaner_test_open(scratch, sh) == NULL, "wrong magic must fail");
    }

    // Header claiming real-sized 21.4M floats or INT32_MAX, but truncated to header only.
    // Must fail without allocating gigabytes.
    {
        int32_t real_w[32];
        for (int i = 0; i < 32; ++i) real_w[i] = i < 15 ? 3 : i < 25 ? 6 : i < 30 ? 16 : i == 30 ? 64 : 8;
        int32_t bad_ns[] = { 0, -1, INT32_MIN, 1, 21402504, INT32_MAX };
        for (size_t k = 0; k < sizeof(bad_ns) / sizeof(bad_ns[0]); ++k) {
            FILE * f = fopen(scratch, "wb");
            if (f) {
                write_bytes(f, "CLEANER1", 8u);
                write_bytes(f, &bad_ns[k], 4u);
                write_bytes(f, real_w, 32u * 4u);
                uint8_t pad[64];
                memset(pad, 0, sizeof(pad));
                write_bytes(f, pad, sizeof(pad));
                fclose(f);
            }
            CHECK(ore_cleaner_open(scratch) == NULL, "truncated/overflowing n=%d must fail", bad_ns[k]);
        }
    }

    // Bad band widths (zero, negative, sum != 257, overflow sum).
    {
        int32_t bad_w[4][4] = {
            { 0, 100, 100, 57 },
            { -1, 100, 100, 58 },
            { 64, 64, 64, 64 },          /* sum = 256 != 257 */
            { INT32_MAX, 1, 1, 1 },      /* signed sum overflow */
        };
        for (int c = 0; c < 4; ++c) {
            FILE * f = fopen(scratch, "wb");
            if (f) {
                int32_t n = 1000;
                write_bytes(f, "CLEANER1", 8u);
                write_bytes(f, &n, 4u);
                write_bytes(f, bad_w[c], 4u * 4u);
                fclose(f);
            }
            CHECK(ore_cleaner_test_open(scratch, sh) == NULL, "bad band widths case %d must fail", c);
        }
    }

    // Truncated by 1 byte & trailing 1 byte on a valid CLEANER1 and CLEANER8 file.
    for (int small = 0; small <= 1; ++small) {
        CHECK(write_model_file(scratch, sh, widths, small, 1, 11u, 0, 0), "write valid model failed");
        FILE * f = fopen(scratch, "rb");
        CHECK(f != NULL, "reopen valid model");
        if (f) {
            fseek(f, 0, SEEK_END);
            long sz = ftell(f);
            fseek(f, 0, SEEK_SET);
            CHECK(sz > 0, "valid model size > 0");
            uint8_t * raw = sz > 0 ? (uint8_t *) malloc((size_t) sz + 16u) : NULL;
            CHECK(raw != NULL && fread(raw, 1u, (size_t) sz, f) == (size_t) sz, "read raw model");
            fclose(f);
            if (raw) {
                // Truncated by 1 byte.
                FILE * tf = fopen(scratch, "wb");
                if (tf) {
                    write_bytes(tf, raw, (size_t) sz - 1u);
                    fclose(tf);
                }
                CHECK(ore_cleaner_test_open(scratch, sh) == NULL, "truncated small=%d must fail", small);

                // Trailing extra byte.
                raw[sz] = 0x55u;
                tf      = fopen(scratch, "wb");
                if (tf) {
                    write_bytes(tf, raw, (size_t) sz + 1u);
                    fclose(tf);
                }
                CHECK(ore_cleaner_test_open(scratch, sh) == NULL, "trailing byte small=%d must fail", small);
                free(raw);
            }
        }
    }

    // NaN weight in CLEANER1 and NaN scale in CLEANER8 (tensor 0 for CLEANER1, big tensor for CLEANER8).
    CHECK(write_model_file(scratch, sh, widths, 0, 1, 12u, 1, 0u), "write nan f32");
    CHECK(ore_cleaner_test_open(scratch, sh) == NULL, "NaN weight in CLEANER1 must fail");

    // In shape_q8, tensor index for mel is a packed tensor (>= 4096); find first packed tensor (first RNN rec or in).
    // With width_dim=16, hidden=32: in=16*128=2048, rec=32*128=4096 (packed!).
    // Band in: 4 * 4 = 16 tensors, owner: 2 tensors -> layer 0 time scale(18), shift(19), in[0](20), rec[0](21 -> 4096!).
    CHECK(write_model_file(scratch, sh, widths, 1, 1, 12u, 1, 21u), "write nan q8");
    CHECK(ore_cleaner_test_open(scratch, sh) == NULL, "NaN scale in CLEANER8 must fail");

    CHECK(live_allocs() == 0, "broken files leaked %ld allocations", live_allocs());
}

// ---- test 2: owner extraction, CLEANER1 vs CLEANER8, boundary lengths ------

static void test_owner_and_boundaries(const char * scratch, const ore_cleaner_shape * sh, const int32_t * widths) {
    // Separator-only file: owner() must return ORE_ERR_INVALID, run() must work.
    CHECK(write_model_file(scratch, sh, widths, 0, 0, 21u, 0, 0u), "write sep-only");
    ore_cleaner * sep = ore_cleaner_test_open(scratch, sh);
    CHECK(sep != NULL, "open sep-only failed");
    if (sep) {
        float * sample = (float *) malloc(8000u * sizeof(float));
        float   own[32];
        fill_signal(sample, 8000, 190.0f, 0.0f);
        CHECK(ore_cleaner_owner(sep, sample, 8000, own) == ORE_ERR_INVALID, "sep-only owner must fail");
        free(sample);
        ore_cleaner_close(sep);
    }

    // Full CLEANER1 and CLEANER8 models with identical seed.
    CHECK(write_model_file(scratch, sh, widths, 0, 1, 33u, 0, 0u), "write full f32");
    ore_cleaner * c1 = ore_cleaner_test_open(scratch, sh);
    CHECK(write_model_file(scratch, sh, widths, 1, 1, 33u, 0, 0u), "write full q8");
    ore_cleaner * c8 = ore_cleaner_test_open(scratch, sh);
    CHECK(c1 != NULL && c8 != NULL, "open full f32 and q8 failed");
    if (!c1 || !c8) {
        ore_cleaner_close(c1);
        ore_cleaner_close(c8);
        return;
    }

    // Owner checks: NULL, short (< 8000), NaN, 8000, 160000 vs 170000 (clamped to first 10 s).
    const int n_long = ORE_CLEANER_MAX_OWNER + 4000;
    float *   voice  = (float *) malloc((size_t) n_long * sizeof(float));
    float     own1[32], own8[32], own_10s[32], own_more[32];
    fill_signal(voice, n_long, 155.0f, 0.0f);

    CHECK(ore_cleaner_owner(NULL, voice, 8000, own1) == ORE_ERR_INVALID, "owner NULL cleaner");
    CHECK(ore_cleaner_owner(c1, NULL, 8000, own1) == ORE_ERR_INVALID, "owner NULL sample");
    CHECK(ore_cleaner_owner(c1, voice, 8000, NULL) == ORE_ERR_INVALID, "owner NULL out");
    CHECK(ore_cleaner_owner(c1, voice, 0, own1) == ORE_ERR_INVALID, "owner 0 samples");
    CHECK(ore_cleaner_owner(c1, voice, 7999, own1) == ORE_ERR_INVALID, "owner 7999 samples");
    voice[100] = NAN;
    CHECK(ore_cleaner_owner(c1, voice, 8000, own1) == ORE_ERR_INVALID, "owner NaN sample");
    fill_signal(voice, n_long, 155.0f, 0.0f);

    CHECK(ore_cleaner_owner(c1, voice, 8000, own1) == ORE_OK && all_finite(own1, sh->owner_dim), "owner 8000 f32");
    CHECK(ore_cleaner_owner(c8, voice, 8000, own8) == ORE_OK && all_finite(own8, sh->owner_dim), "owner 8000 q8");
    CHECK(max_abs_diff(own1, own8, sh->owner_dim) < 0.05f,
          "CLEANER1 vs CLEANER8 owner diff too large: %f", max_abs_diff(own1, own8, sh->owner_dim));

    CHECK(ore_cleaner_owner(c1, voice, ORE_CLEANER_MAX_OWNER, own_10s) == ORE_OK, "owner 10s");
    CHECK(ore_cleaner_owner(c1, voice, n_long, own_more) == ORE_OK, "owner >10s");
    CHECK(memcmp(own_10s, own_more, (size_t) sh->owner_dim * sizeof(float)) == 0,
          "owner >10s must clamp identically to first 10s");

    // Take boundary lengths: 0, 1, 255, 256, 511 -> "not cleaned" (ORE_ERR_INVALID); 512, 513, 640 -> ORE_OK.
    float clip[1024], out[1024];
    fill_signal(clip, 1024, 210.0f, 0.0f);

    const int too_short[] = { 0, 1, 255, 256, 511 };
    for (size_t k = 0; k < sizeof(too_short) / sizeof(too_short[0]); ++k) {
        const int n = too_short[k];
        CHECK(ore_cleaner_run(c1, clip, n, own1, out, 1) == ORE_ERR_INVALID,
              "run n=%d must come back as not cleaned", n);
        ore_cleaner_take * t = ore_cleaner_begin(c1, own1, 2.0f, 1.0f, 1);
        CHECK(t != NULL, "begin for short n=%d", n);
        if (t) {
            CHECK(ore_cleaner_hear(t, n > 0 ? clip : NULL, n) == ORE_OK, "hear n=%d", n);
            CHECK(ore_cleaner_heard(t) == n, "heard count n=%d", n);
            CHECK(ore_cleaner_finish(t, out) == ORE_ERR_INVALID,
                  "streaming finish n=%d must come back as not cleaned", n);
            ore_cleaner_forget(t);
        }
    }

    const int valid_lens[] = { 512, 513, 640, 1024 };
    for (size_t k = 0; k < sizeof(valid_lens) / sizeof(valid_lens[0]); ++k) {
        const int n = valid_lens[k];
        CHECK(ore_cleaner_run(c1, clip, n, own1, out, 1) == ORE_OK && all_finite(out, n),
              "run n=%d must succeed", n);
        float out_stream[1024];
        ore_cleaner_take * t = ore_cleaner_begin(c1, own1, 0.0f, 0.0f, 1);
        CHECK(t != NULL, "begin piece=0 n=%d", n);
        if (t) {
            CHECK(ore_cleaner_hear(t, clip, n) == ORE_OK, "hear n=%d", n);
            CHECK(ore_cleaner_finish(t, out_stream) == ORE_OK, "finish n=%d", n);
            CHECK(memcmp(out, out_stream, (size_t) n * sizeof(float)) == 0,
                  "run vs begin(0,0) mismatch at n=%d", n);
            // Second finish and hear after finish must fail cleanly.
            CHECK(ore_cleaner_finish(t, out_stream) == ORE_ERR_INVALID, "double finish must fail");
            CHECK(ore_cleaner_hear(t, clip, 16) == ORE_ERR_INVALID, "hear after finish must fail");
            ore_cleaner_forget(t);
        }
    }

    // Bad arguments & extreme thread counts (no stack overflow!).
    CHECK(ore_cleaner_begin(c1, own1, -1.0f, 0.0f, 1) == NULL, "negative piece");
    CHECK(ore_cleaner_begin(c1, own1, 1.0f, -0.5f, 1) == NULL, "negative after");
    CHECK(ore_cleaner_begin(c1, own1, NAN, 0.0f, 1) == NULL, "NaN piece");
    CHECK(ore_cleaner_begin(c1, NULL, 1.0f, 0.5f, 1) == NULL, "NULL owner");
    own1[0] = NAN;
    CHECK(ore_cleaner_begin(c1, own1, 1.0f, 0.5f, 1) == NULL, "NaN owner");
    own1[0] = own_10s[0];
    CHECK(ore_cleaner_run(c1, clip, 512, own1, out, 0) == ORE_OK, "threads=0 clamped");
    CHECK(ore_cleaner_run(c1, clip, 512, own1, out, -3) == ORE_OK, "threads=-3 clamped");
    CHECK(ore_cleaner_run(c1, clip, 512, own1, out, 99) == ORE_OK, "threads=99 clamped safely");
    clip[10] = NAN;
    CHECK(ore_cleaner_run(c1, clip, 512, own1, out, 1) == ORE_ERR_INVALID, "NaN sample refused");

    free(voice);
    ore_cleaner_close(c1);
    ore_cleaner_close(c8);
    ore_cleaner_close(NULL);
    ore_cleaner_forget(NULL);
    CHECK(live_allocs() == 0, "owner/boundaries leaked %ld allocations", live_allocs());
}

// ---- test 3: streaming vs one-shot equivalence & threads -------------------

static void test_streaming_equivalence(const char * scratch, const ore_cleaner_shape * sh, const int32_t * widths) {
    CHECK(write_model_file(scratch, sh, widths, 1, 0, 55u, 0, 0u), "write q8 sep");
    ore_cleaner * c = ore_cleaner_test_open(scratch, sh);
    CHECK(c != NULL, "open q8 sep");
    if (!c) return;

    float owner[32];
    for (int i = 0; i < sh->owner_dim; ++i) owner[i] = 0.1f * (float) (i - 5);

    // 6.3 s clip whose amplitude jumps after 3.5 s (exercises t->top invariance).
    const int n      = 6 * ORE_CLEANER_SAMPLE_RATE + 4800;
    float *   sound  = (float *) malloc((size_t) n * sizeof(float));
    float *   y_once = (float *) malloc((size_t) n * sizeof(float));
    float *   y_100  = (float *) malloc((size_t) n * sizeof(float));
    float *   y_odd  = (float *) malloc((size_t) n * sizeof(float));
    float *   y_2t   = (float *) malloc((size_t) n * sizeof(float));
    float *   y_4t   = (float *) malloc((size_t) n * sizeof(float));
    fill_signal(sound, n, 185.0f, 3.5f);

    // All at once with piece=2, after=1.
    ore_cleaner_take * t = ore_cleaner_begin(c, owner, 2.0f, 1.0f, 1);
    CHECK(t && ore_cleaner_hear(t, sound, n) == ORE_OK && ore_cleaner_finish(t, y_once) == ORE_OK,
          "stream all-at-once");
    ore_cleaner_forget(t);

    // Tenths of a second (1600 samples) with piece=2, after=1.
    t = ore_cleaner_begin(c, owner, 2.0f, 1.0f, 1);
    CHECK(t != NULL, "begin 100ms");
    if (t) {
        // What is cleaned while the sound still comes is what the end gives.
        const int half = 3 * ORE_CLEANER_SAMPLE_RATE + 1600;
        CHECK(ore_cleaner_so_far(t, 0, NULL, n) == 0, "so far: nothing was heard");
        int early = 0;
        for (int at = 0; at < n; at += 1600) {
            const int chunk = n - at < 1600 ? n - at : 1600;
            CHECK(ore_cleaner_hear(t, sound + at, chunk) == ORE_OK, "hear 100ms at %d", at);
            if (at + chunk == half) {
                early = ore_cleaner_so_far(t, 0, y_2t, n);
                CHECK(early > 3 * ORE_CLEANER_SAMPLE_RATE / 2 && early <= 2 * ORE_CLEANER_SAMPLE_RATE, "so far: %d", early);
                CHECK(ore_cleaner_so_far(t, 100, y_4t, 50) == 50 && memcmp(y_4t, y_2t + 100, 50 * sizeof(float)) == 0,
                      "so far: a stretch of it");
                CHECK(ore_cleaner_so_far(t, early, y_4t, n) == 0 && ore_cleaner_so_far(t, -1, y_4t, n) == 0 &&
                          ore_cleaner_so_far(NULL, 0, y_4t, n) == 0,
                      "so far: more than there is");
            }
        }
        CHECK(ore_cleaner_finish(t, y_100) == ORE_OK, "finish 100ms");
        CHECK(memcmp(y_100, y_2t, (size_t) early * sizeof(float)) == 0, "so far: the end changed it");
        ore_cleaner_forget(t);
    }

    // Uneven chunks (including 0-sample calls).
    t = ore_cleaner_begin(c, owner, 2.0f, 1.0f, 1);
    CHECK(t != NULL, "begin uneven");
    if (t) {
        const int sizes[] = { 0, 137, 511, 1600, 3333, 19, 4096 };
        int       at = 0, si = 0;
        while (at < n) {
            int chunk = sizes[si++ % 7];
            if (chunk > n - at) chunk = n - at;
            CHECK(ore_cleaner_hear(t, chunk ? sound + at : NULL, chunk) == ORE_OK, "hear uneven");
            at += chunk;
        }
        CHECK(ore_cleaner_finish(t, y_odd) == ORE_OK, "finish uneven");
        ore_cleaner_forget(t);
    }

    CHECK(all_finite(y_once, n) && all_finite(y_100, n) && all_finite(y_odd, n), "stream outputs finite");
    CHECK(memcmp(y_once, y_100, (size_t) n * sizeof(float)) == 0,
          "all-at-once vs 0.1s chunks differed (max diff %g)", max_abs_diff(y_once, y_100, n));
    CHECK(memcmp(y_once, y_odd, (size_t) n * sizeof(float)) == 0,
          "all-at-once vs uneven chunks differed (max diff %g)", max_abs_diff(y_once, y_odd, n));

    // Multi-thread parity (2 and 4 threads vs 1 thread).
    t = ore_cleaner_begin(c, owner, 2.0f, 1.0f, 2);
    CHECK(t && ore_cleaner_hear(t, sound, n) == ORE_OK && ore_cleaner_finish(t, y_2t) == ORE_OK, "stream 2t");
    ore_cleaner_forget(t);

    t = ore_cleaner_begin(c, owner, 2.0f, 1.0f, 4);
    CHECK(t && ore_cleaner_hear(t, sound, n) == ORE_OK && ore_cleaner_finish(t, y_4t) == ORE_OK, "stream 4t");
    ore_cleaner_forget(t);

    CHECK(max_abs_diff(y_once, y_2t, n) < 1e-5f, "2t vs 1t diff %g", max_abs_diff(y_once, y_2t, n));
    CHECK(max_abs_diff(y_once, y_4t, n) < 1e-5f, "4t vs 1t diff %g", max_abs_diff(y_once, y_4t, n));

    free(sound);
    free(y_once);
    free(y_100);
    free(y_odd);
    free(y_2t);
    free(y_4t);
    ore_cleaner_close(c);
    CHECK(live_allocs() == 0, "streaming test leaked %ld allocations", live_allocs());
}

// ---- test 4: wide single band (4 * max_width > mask) -----------------------

static void test_wide_band(const char * scratch, const ore_cleaner_shape * sh) {
    const int32_t wide_w[4] = { 254, 1, 1, 1 };
    CHECK(write_model_file(scratch, sh, wide_w, 0, 0, 77u, 0, 0u), "write wide band");
    ore_cleaner * c = ore_cleaner_test_open(scratch, sh);
    CHECK(c != NULL, "open wide band");
    if (!c) return;
    float owner[32], x[1024], y[1024];
    for (int i = 0; i < sh->owner_dim; ++i) owner[i] = 0.05f * (float) i;
    fill_signal(x, 1024, 240.0f, 0.0f);
    CHECK(ore_cleaner_run(c, x, 1024, owner, y, 2) == ORE_OK && all_finite(y, 1024), "wide band run");
    ore_cleaner_close(c);
    CHECK(live_allocs() == 0, "wide band leaked %ld allocations", live_allocs());
}

// ---- test 5: two takes at once on one shared cleaner -----------------------

typedef struct {
    const ore_cleaner * c;
    const float *       sound;
    int                 n;
    const float *       owner;
    float *             out;
    int                 threads;
    int                 streaming;
    ore_status          status;
} worker_arg_t;

#if defined(_WIN32)
static DWORD WINAPI concurrent_worker(LPVOID arg) {
#else
static void * concurrent_worker(void * arg) {
#endif
    worker_arg_t * w = (worker_arg_t *) arg;
    if (!w->streaming) {
        w->status = ore_cleaner_run(w->c, w->sound, w->n, w->owner, w->out, w->threads);
    } else {
        ore_cleaner_take * t = ore_cleaner_begin(w->c, w->owner, 1.0f, 0.5f, w->threads);
        if (!t) {
            w->status = ORE_ERR_MEMORY;
        } else {
            w->status = ORE_OK;
            for (int at = 0; at < w->n && w->status == ORE_OK; at += 1600) {
                const int chunk = w->n - at < 1600 ? w->n - at : 1600;
                w->status       = ore_cleaner_hear(t, w->sound + at, chunk);
            }
            if (w->status == ORE_OK) w->status = ore_cleaner_finish(t, w->out);
            ore_cleaner_forget(t);
        }
    }
#if defined(_WIN32)
    return 0;
#else
    return NULL;
#endif
}

static void test_two_takes_at_once(const char * scratch, const ore_cleaner_shape * sh, const int32_t * widths) {
    CHECK(write_model_file(scratch, sh, widths, 1, 0, 88u, 0, 0u), "write concurrent model");
    ore_cleaner * c = ore_cleaner_test_open(scratch, sh);
    CHECK(c != NULL, "open concurrent model");
    if (!c) return;

    const int n  = 3 * ORE_CLEANER_SAMPLE_RATE;
    float *   s1 = (float *) malloc((size_t) n * sizeof(float));
    float *   s2 = (float *) malloc((size_t) n * sizeof(float));
    float *   r1 = (float *) malloc((size_t) n * sizeof(float));
    float *   r2 = (float *) malloc((size_t) n * sizeof(float));
    float *   o1 = (float *) malloc((size_t) n * sizeof(float));
    float *   o2 = (float *) malloc((size_t) n * sizeof(float));
    float     own1[32], own2[32];
    fill_signal(s1, n, 140.0f, 0.0f);
    fill_signal(s2, n, 310.0f, 0.0f);
    for (int i = 0; i < sh->owner_dim; ++i) {
        own1[i] = 0.2f * sinf((float) i);
        own2[i] = 0.2f * cosf((float) i);
    }

    // Reference serial outputs.
    worker_arg_t ref1 = { c, s1, n, own1, r1, 2, 1, ORE_ERR_INVALID };
    worker_arg_t ref2 = { c, s2, n, own2, r2, 2, 0, ORE_ERR_INVALID };
    concurrent_worker(&ref1);
    concurrent_worker(&ref2);
    CHECK(ref1.status == ORE_OK && ref2.status == ORE_OK, "serial refs failed");

    // Concurrent execution on two threads sharing `c`.
    worker_arg_t w1 = { c, s1, n, own1, o1, 2, 1, ORE_ERR_INVALID };
    worker_arg_t w2 = { c, s2, n, own2, o2, 2, 0, ORE_ERR_INVALID };
#if defined(_WIN32)
    HANDLE th = CreateThread(NULL, 0, concurrent_worker, &w2, 0, NULL);
    concurrent_worker(&w1);
    if (th) {
        WaitForSingleObject(th, INFINITE);
        CloseHandle(th);
    }
#else
    pthread_t th;
    CHECK(pthread_create(&th, NULL, concurrent_worker, &w2) == 0, "pthread_create concurrent");
    concurrent_worker(&w1);
    pthread_join(th, NULL);
#endif

    CHECK(w1.status == ORE_OK && w2.status == ORE_OK, "concurrent takes failed");
    CHECK(max_abs_diff(r1, o1, n) < 1e-5f, "concurrent take 1 diverged (%g)", max_abs_diff(r1, o1, n));
    CHECK(max_abs_diff(r2, o2, n) < 1e-5f, "concurrent take 2 diverged (%g)", max_abs_diff(r2, o2, n));

    free(s1);
    free(s2);
    free(r1);
    free(r2);
    free(o1);
    free(o2);
    ore_cleaner_close(c);
    CHECK(live_allocs() == 0, "concurrent test leaked %ld allocations", live_allocs());
}

// ---- test 6: ten-minute take -----------------------------------------------

static void test_ten_minute_take(const char * scratch) {
    const ore_cleaner_shape tiny   = { 4, 4, 4, 1, 8, 8, 8, 4 };
    const int32_t           widths = 64;
    const int32_t           w4[4]  = { widths, widths, widths, 257 - 3 * widths };
    CHECK(write_model_file(scratch, &tiny, w4, 0, 0, 99u, 0, 0u), "write tiny model");
    ore_cleaner * c = ore_cleaner_test_open(scratch, &tiny);
    CHECK(c != NULL, "open tiny model");
    if (!c) return;

    float owner[8];
    for (int i = 0; i < 8; ++i) owner[i] = 0.1f * (float) (i + 1);

    const int total   = 10 * 60 * ORE_CLEANER_SAMPLE_RATE;  /* 9,600,000 samples (10 minutes) */
    const int chunk_n = 16000;                              /* 1.0 s chunks */
    float *   chunk   = (float *) malloc((size_t) chunk_n * sizeof(float));
    float *   out     = (float *) malloc((size_t) total * sizeof(float));
    CHECK(chunk && out, "alloc 10-minute buffers");
    if (chunk && out) {
        fill_signal(chunk, chunk_n, 175.0f, 0.0f);
        ore_cleaner_take * t = ore_cleaner_begin(c, owner, 2.0f, 1.0f, 2);
        CHECK(t != NULL, "begin 10-minute take");
        if (t) {
            ore_status st = ORE_OK;
            for (int fed = 0; fed < total && st == ORE_OK; fed += chunk_n) {
                st = ore_cleaner_hear(t, chunk, chunk_n);
            }
            CHECK(st == ORE_OK, "hear 10-minute take failed (%d)", (int) st);
            CHECK(ore_cleaner_heard(t) == total, "10-minute heard=%d != %d", ore_cleaner_heard(t), total);
            CHECK(ore_cleaner_finish(t, out) == ORE_OK, "finish 10-minute take");
            CHECK(all_finite(out, total), "10-minute output non-finite");
            ore_cleaner_forget(t);
        }
    }
    free(chunk);
    free(out);
    ore_cleaner_close(c);
    CHECK(live_allocs() == 0, "10-minute take leaked %ld allocations", live_allocs());
}

// ---- test 7: memory given back on every allocation failure path ------------

static void test_oom_paths(const char * scratch, const ore_cleaner_shape * sh, const int32_t * widths) {
    CHECK(write_model_file(scratch, sh, widths, 1, 1, 101u, 0, 0u), "write oom model");

    // 1. Every allocation inside open().
    for (long fail_at = 0; fail_at < 8; ++fail_at) {
        alloc_mu_lock();
        g_asked     = 0;
        g_refuse_at = fail_at;
        alloc_mu_unlock();
        ore_cleaner * c = ore_cleaner_test_open(scratch, sh);
        alloc_mu_lock();
        g_refuse_at       = -1;
        const long needed = g_asked;
        alloc_mu_unlock();
        if (fail_at < needed) CHECK(c == NULL, "open OOM at %ld should fail", fail_at);
        ore_cleaner_close(c);
        CHECK(live_allocs() == 0, "open OOM at %ld leaked %ld", fail_at, live_allocs());
        if (fail_at >= needed) break;
    }

    ore_cleaner * c = ore_cleaner_test_open(scratch, sh);
    CHECK(c != NULL, "open for OOM suite");
    if (!c) return;
    const long base_allocs = live_allocs();

    float * sample = (float *) malloc(8000u * sizeof(float));
    float   owner[32];
    fill_signal(sample, 8000, 160.0f, 0.0f);

    // 2. Every allocation inside owner().
    for (long fail_at = 0; fail_at < 32; ++fail_at) {
        alloc_mu_lock();
        g_asked     = 0;
        g_refuse_at = fail_at;
        alloc_mu_unlock();
        const ore_status st = ore_cleaner_owner(c, sample, 8000, owner);
        alloc_mu_lock();
        g_refuse_at       = -1;
        const long needed = g_asked;
        alloc_mu_unlock();
        if (fail_at < needed) CHECK(st == ORE_ERR_MEMORY, "owner OOM at %ld expected MEMORY got %d", fail_at, (int) st);
        else CHECK(st == ORE_OK, "owner past OOM at %ld failed", fail_at);
        CHECK(live_allocs() == base_allocs, "owner OOM at %ld leaked %ld", fail_at, live_allocs() - base_allocs);
        if (fail_at >= needed) break;
    }

    // 3. Every allocation inside begin() + hear() (including streaming clean) + finish().
    const int n_clip = 4 * ORE_CLEANER_SAMPLE_RATE;
    float *   clip   = (float *) malloc((size_t) n_clip * sizeof(float));
    float *   out    = (float *) malloc((size_t) n_clip * sizeof(float));
    fill_signal(clip, n_clip, 200.0f, 0.0f);

    for (long fail_at = 0; fail_at < 128; ++fail_at) {
        alloc_mu_lock();
        g_asked     = 0;
        g_refuse_at = fail_at;
        alloc_mu_unlock();

        ore_cleaner_take * t  = ore_cleaner_begin(c, owner, 2.0f, 1.0f, 2);
        ore_status         st = t ? ORE_OK : ORE_ERR_MEMORY;
        for (int at = 0; at < n_clip && st == ORE_OK; at += 16000) {
            st = ore_cleaner_hear(t, clip + at, 16000);
        }
        if (t && st == ORE_OK) st = ore_cleaner_finish(t, out);
        ore_cleaner_forget(t);

        alloc_mu_lock();
        g_refuse_at       = -1;
        const long needed = g_asked;
        alloc_mu_unlock();

        if (fail_at < needed) {
            CHECK(st == ORE_ERR_MEMORY, "stream OOM at %ld expected MEMORY got %d", fail_at, (int) st);
        } else {
            CHECK(st == ORE_OK, "stream past OOM at %ld failed", fail_at);
        }
        CHECK(live_allocs() == base_allocs, "stream OOM at %ld leaked %ld", fail_at, live_allocs() - base_allocs);
        if (fail_at >= needed) break;
    }

    // 4. Mid-take abandonment via forget() without finish().
    {
        ore_cleaner_take * t = ore_cleaner_begin(c, owner, 2.0f, 1.0f, 2);
        CHECK(t && ore_cleaner_hear(t, clip, n_clip) == ORE_OK, "mid-take hear");
        ore_cleaner_forget(t);
        CHECK(live_allocs() == base_allocs, "mid-take forget leaked %ld", live_allocs() - base_allocs);
    }

    free(sample);
    free(clip);
    free(out);
    ore_cleaner_close(c);
    CHECK(live_allocs() == 0, "OOM suite ended with %ld live allocations", live_allocs());
}

// ---- test 8: independent double-precision reference-math check -------------

static double ref_sig(double x) { return 1.0 / (1.0 + exp(-x)); }

static void ref_bilstm_residual(
    const cl_rnn_weights * w,
    int                    W,
    int                    H,
    double *               x,
    int                    steps,
    int                    batch) {
    const int G = 4 * H;
    double *  n = (double *) calloc((size_t) steps * (size_t) batch * (size_t) W, sizeof(double));
    double *  y = (double *) calloc((size_t) steps * (size_t) batch * (size_t) (2 * H), sizeof(double));
    double *  h = (double *) calloc((size_t) H, sizeof(double));
    double *  c = (double *) calloc((size_t) H, sizeof(double));
    double *  g = (double *) calloc((size_t) G, sizeof(double));
    CHECK(n && y && h && c && g, "ref_bilstm alloc");
    if (!n || !y || !h || !c || !g) goto done;

    for (int b = 0; b < batch; ++b) {
        double sum = 0.0, sq = 0.0;
        const double cnt = (double) steps * (double) W;
        for (int s = 0; s < steps; ++s) {
            for (int i = 0; i < W; ++i) {
                const double v = x[(s * batch + b) * W + i];
                sum += v;
                sq  += v * v;
            }
        }
        const double mean = sum / cnt;
        double       var  = sq / cnt - mean * mean;
        if (var < 0.0) var = 0.0;
        const double inv = 1.0 / sqrt(var + (double) CL_EPS);
        for (int s = 0; s < steps; ++s) {
            for (int i = 0; i < W; ++i) {
                const int idx = (s * batch + b) * W + i;
                n[idx]        = (x[idx] - mean) * inv * (double) w->scale[i] + (double) w->shift[i];
            }
        }
        for (int back = 0; back < 2; ++back) {
            memset(h, 0, (size_t) H * sizeof(double));
            memset(c, 0, (size_t) H * sizeof(double));
            for (int s = 0; s < steps; ++s) {
                const int t = back ? steps - 1 - s : s;
                for (int j = 0; j < G; ++j) {
                    double acc = (double) w->bias[back][j];
                    for (int i = 0; i < W; ++i) {
                        acc += n[(t * batch + b) * W + i] * (double) w->in[back][i * G + j];
                    }
                    for (int i = 0; i < H; ++i) {
                        acc += h[i] * (double) w->rec[back][i * G + j];
                    }
                    g[j] = acc;
                }
                for (int i = 0; i < H; ++i) {
                    const double ig = ref_sig(g[i]);
                    const double fg = ref_sig(g[H + i]);
                    const double cg = tanh(g[2 * H + i]);
                    const double og = ref_sig(g[3 * H + i]);
                    c[i]            = fg * c[i] + ig * cg;
                    h[i]            = og * tanh(c[i]);
                    y[(t * batch + b) * (2 * H) + back * H + i] = h[i];
                }
            }
        }
    }
    for (int r = 0; r < steps * batch; ++r) {
        for (int i = 0; i < W; ++i) {
            double acc = (double) w->proj_bias[i];
            for (int j = 0; j < 2 * H; ++j) {
                acc += y[r * (2 * H) + j] * (double) w->proj[j * W + i];
            }
            x[r * W + i] += acc;
        }
    }
done:
    free(n);
    free(y);
    free(h);
    free(c);
    free(g);
}

static void test_reference_math(const char * scratch) {
    // 1. Fast activations vs libm double-precision and NaN/Inf safety.
    for (int i = -80; i <= 80; ++i) {
        const float  x = (float) i * 0.1f;
        const double e = exp((double) x);
        CHECK(fabs((double) cl_quick_exp(x) - e) <= 5e-6 * e + 1e-7, "cl_quick_exp(%g)", x);
        CHECK(fabs((double) cl_quick_tanh(x) - tanh((double) x)) < 2e-5, "cl_quick_tanh(%g)", x);
        CHECK(fabs((double) cl_quick_sigmoid(x) - ref_sig((double) x)) < 2e-5, "cl_quick_sigmoid(%g)", x);
    }
    CHECK(isfinite(cl_quick_exp(NAN)) && isfinite(cl_quick_exp(INFINITY)) && isfinite(cl_quick_exp(-INFINITY)),
          "cl_quick_exp non-finite guard");
    CHECK(isfinite(cl_quick_tanh(NAN)) && isfinite(cl_quick_tanh(INFINITY)) && isfinite(cl_quick_tanh(-INFINITY)),
          "cl_quick_tanh non-finite guard");

    // 2. Tiny BSRNN end-to-end vs independent double-precision reference.
    const ore_cleaner_shape ref_sh = { 2, 2, 2, 1, 4, 2, 8, 2 };
    const int32_t           w2[2]  = { 128, 129 };
    CHECK(write_model_file(scratch, &ref_sh, w2, 0, 0, 2026u, 0, 0u), "write ref model");
    ore_cleaner * c = ore_cleaner_test_open(scratch, &ref_sh);
    CHECK(c != NULL, "open ref model");
    if (!c) return;

    // 2a. Verify cl_fft against naive double-precision DFT and exact round-trip.
    float fr[CL_WIN], fi[CL_WIN], f0r[CL_WIN], f0i[CL_WIN];
    for (int i = 0; i < CL_WIN; ++i) {
        fr[i]  = sinf(0.13f * (float) i) + 0.4f * cosf(0.37f * (float) i);
        fi[i]  = 0.25f * sinf(0.29f * (float) i);
        f0r[i] = fr[i];
        f0i[i] = fi[i];
    }
    cl_fft(fr, fi, c->tw_c, c->tw_s, 0);
    double max_dft = 0.0;
    for (int k = 0; k < CL_WIN; ++k) {
        double dr = 0.0, di = 0.0;
        for (int n = 0; n < CL_WIN; ++n) {
            const double ang = -2.0 * CL_PI * (double) k * (double) n / (double) CL_WIN;
            const double ca = cos(ang), sa = sin(ang);
            dr += (double) f0r[n] * ca - (double) f0i[n] * sa;
            di += (double) f0r[n] * sa + (double) f0i[n] * ca;
        }
        const double err = fabs((double) fr[k] - dr) + fabs((double) fi[k] - di);
        if (err > max_dft) max_dft = err;
    }
    CHECK(max_dft < 1e-3, "cl_fft vs naive DFT error %g", max_dft);
    cl_fft(fr, fi, c->tw_c, c->tw_s, 1);
    double max_rt = 0.0;
    for (int i = 0; i < CL_WIN; ++i) {
        const double err = fabs((double) fr[i] / (double) CL_WIN - (double) f0r[i]) +
                           fabs((double) fi[i] / (double) CL_WIN - (double) f0i[i]);
        if (err > max_rt) max_rt = err;
    }
    CHECK(max_rt < 1e-4, "cl_fft inverse round-trip error %g", max_rt);

    // 2b. Full BSRNN reference pass on 640 samples (T = 6 frames).
    const int N     = 640;
    const int T     = N / CL_HOP + 1;
    const int B     = ref_sh.bands;
    const int W     = ref_sh.width_dim;
    const int H     = ref_sh.hidden;
    const int M     = ref_sh.mask;
    float     owner[2] = { 0.45f, -0.35f };
    float     sound[640], got[640];
    fill_signal(sound, N, 220.0f, 0.0f);
    CHECK(ore_cleaner_run(c, sound, N, owner, got, 1) == ORE_OK, "ref run failed");

    double win[CL_WIN];
    for (int i = 0; i < CL_WIN; ++i) win[i] = 0.5 - 0.5 * cos(2.0 * CL_PI * (double) i / (double) CL_WIN);
    double top = 1e-6;
    for (int i = 0; i < N; ++i) {
        const double a = fabs((double) sound[i]);
        if (a > top) top = a;
    }

    double re[6][CL_BINS], im[6][CL_BINS];
    for (int t = 0; t < T; ++t) {
        double frame[CL_WIN];
        for (int i = 0; i < CL_WIN; ++i) {
            int k = t * CL_HOP + i - CL_WIN / 2;
            if (k < 0) k = -k;
            if (k >= N) k = 2 * (N - 1) - k;
            frame[i] = (double) sound[k] / top * win[i];
        }
        for (int k = 0; k < CL_BINS; ++k) {
            double dr = 0.0, di = 0.0;
            for (int n = 0; n < CL_WIN; ++n) {
                const double ang = -2.0 * CL_PI * (double) k * (double) n / (double) CL_WIN;
                dr += frame[n] * cos(ang);
                di += frame[n] * sin(ang);
            }
            re[t][k] = dr;
            im[t][k] = di;
        }
    }

    double who[2];
    for (int i = 0; i < W; ++i) {
        who[i] = (double) c->owner_b[i] +
                 (double) owner[0] * (double) c->owner_w[0 * W + i] +
                 (double) owner[1] * (double) c->owner_w[1 * W + i];
    }

    double x[6 * 2 * 2];
    for (int k = 0, at = 0; k < B; at += c->width[k++]) {
        const int bw  = c->width[k];
        const int dim = 2 * bw;
        double    buf[6 * 258];
        double    sum = 0.0, sq = 0.0;
        for (int s = 0; s < T; ++s) {
            for (int i = 0; i < bw; ++i) {
                buf[s * dim + i]      = re[s][at + i];
                buf[s * dim + bw + i] = im[s][at + i];
                sum += re[s][at + i] + im[s][at + i];
                sq  += re[s][at + i] * re[s][at + i] + im[s][at + i] * im[s][at + i];
            }
        }
        const double mean = sum / (double) (T * dim);
        double       var  = sq / (double) (T * dim) - mean * mean;
        if (var < 0.0) var = 0.0;
        const double inv = 1.0 / sqrt(var + (double) CL_EPS);
        for (int s = 0; s < T; ++s) {
            for (int i = 0; i < dim; ++i) {
                buf[s * dim + i] = (buf[s * dim + i] - mean) * inv * (double) c->in[k].scale[i] +
                                   (double) c->in[k].shift[i];
            }
            for (int j = 0; j < W; ++j) {
                double acc = (double) c->in[k].b[j];
                for (int i = 0; i < dim; ++i) acc += buf[s * dim + i] * (double) c->in[k].w[i * W + j];
                x[(s * B + k) * W + j] = acc * who[j];
            }
        }
    }

    ref_bilstm_residual(c->time, W, H, x, T, B);
    double u[2 * 6 * 2];
    for (int s = 0; s < T; ++s) {
        for (int k = 0; k < B; ++k) {
            for (int i = 0; i < W; ++i) u[(k * T + s) * W + i] = x[(s * B + k) * W + i];
        }
    }
    ref_bilstm_residual(c->across, W, H, u, B, T);

    for (int k = 0, at = 0; k < B; at += c->width[k++]) {
        const cl_band_out * o   = c->out + k;
        const int           bw  = c->width[k];
        double              e[6 * 2];
        double              sum = 0.0, sq = 0.0;
        for (int i = 0; i < T * W; ++i) {
            e[i] = u[k * T * W + i];
            sum += e[i];
            sq  += e[i] * e[i];
        }
        const double mean = sum / (double) (T * W);
        double       var  = sq / (double) (T * W) - mean * mean;
        if (var < 0.0) var = 0.0;
        const double inv = 1.0 / sqrt(var + (double) CL_EPS);
        for (int s = 0; s < T; ++s) {
            double h1[4], h2[4];
            for (int i = 0; i < W; ++i) {
                e[s * W + i] = (e[s * W + i] - mean) * inv * (double) o->scale[i] + (double) o->shift[i];
            }
            for (int j = 0; j < M; ++j) {
                double acc = (double) o->b1[j];
                for (int i = 0; i < W; ++i) acc += e[s * W + i] * (double) o->w1[i * M + j];
                h1[j] = tanh(acc);
            }
            for (int j = 0; j < M; ++j) {
                double acc = (double) o->b2[j];
                for (int i = 0; i < M; ++i) acc += h1[i] * (double) o->w2[i * M + j];
                h2[j] = tanh(acc);
            }
            double q[4 * 129];
            for (int j = 0; j < 4 * bw; ++j) {
                double acc = (double) o->b3[j];
                for (int i = 0; i < M; ++i) acc += h2[i] * (double) o->w3[i * (4 * bw) + j];
                q[j] = acc;
            }
            for (int i = 0; i < bw; ++i) {
                const double mr = q[i] * ref_sig(q[2 * bw + i]);
                const double mi = q[bw + i] * ref_sig(q[3 * bw + i]);
                const double r0 = re[s][at + i];
                const double m0 = im[s][at + i];
                re[s][at + i]   = r0 * mr - m0 * mi;
                im[s][at + i]   = r0 * mi + m0 * mr;
            }
        }
    }

    double ola_sum[640 + CL_WIN];
    double ola_w[640 + CL_WIN];
    memset(ola_sum, 0, sizeof(ola_sum));
    memset(ola_w, 0, sizeof(ola_w));
    for (int t = 0; t < T; ++t) {
        double fr_full[CL_WIN], fi_full[CL_WIN];
        for (int k = 0; k < CL_BINS; ++k) {
            fr_full[k] = re[t][k];
            fi_full[k] = im[t][k];
        }
        fi_full[0]          = 0.0;
        fi_full[CL_WIN / 2] = 0.0;
        for (int k = 1; k < CL_WIN / 2; ++k) {
            fr_full[CL_WIN - k] = fr_full[k];
            fi_full[CL_WIN - k] = -fi_full[k];
        }
        for (int n = 0; n < CL_WIN; ++n) {
            double dr = 0.0;
            for (int k = 0; k < CL_WIN; ++k) {
                const double ang = 2.0 * CL_PI * (double) k * (double) n / (double) CL_WIN;
                dr += fr_full[k] * cos(ang) - fi_full[k] * sin(ang);
            }
            const int pos = t * CL_HOP + n;
            ola_sum[pos] += (dr / (double) CL_WIN) * win[n];
            ola_w[pos]   += win[n] * win[n];
        }
    }

    double max_err = 0.0, ref_peak = 0.0;
    for (int i = 0; i < N; ++i) {
        const int    pos = i + CL_WIN / 2;
        const double wv  = ola_w[pos] > 1e-11 ? ola_w[pos] : 1.0;
        const double rv  = ola_sum[pos] / wv * top;
        if (fabs(rv) > ref_peak) ref_peak = fabs(rv);
        const double err = fabs((double) got[i] - rv);
        if (err > max_err) max_err = err;
    }
    CHECK(ref_peak > 1e-4, "reference output unexpectedly silent (%g)", ref_peak);
    CHECK(max_err < 5e-4, "BSRNN forward diverged from double reference (max_err=%g)", max_err);

    ore_cleaner_close(c);
    CHECK(live_allocs() == 0, "reference math leaked %ld allocations", live_allocs());
}

// ---- test 9: abort callback & Metal GPU parity -----------------------------

typedef struct {
    int calls;
    int stop_at;
} abort_probe_t;

static int test_abort_cb(void * user) {
    abort_probe_t * p = (abort_probe_t *) user;
    ++p->calls;
    return p->stop_at > 0 && p->calls >= p->stop_at;
}

static void test_abort_and_gpu(const char * scratch, const ore_cleaner_shape * sh, const int32_t * widths) {
    CHECK(write_model_file(scratch, sh, widths, 1, 0, 131u, 0, 0u), "write abort/gpu model");
    ore_cleaner * c = ore_cleaner_test_open(scratch, sh);
    CHECK(c != NULL, "open abort/gpu model");
    if (!c) return;
    const long base_allocs = live_allocs();

    float owner[32];
    for (int i = 0; i < sh->owner_dim; ++i) owner[i] = 0.08f * (float) (i - 3);
    const int n = 4 * ORE_CLEANER_SAMPLE_RATE;
    float * clip = (float *) malloc((size_t) n * sizeof(float));
    float * ref_cpu = (float *) malloc((size_t) n * sizeof(float));
    float * ref_stream_cpu = (float *) malloc((size_t) n * sizeof(float));
    float * out = (float *) malloc((size_t) n * sizeof(float));
    fill_signal(clip, n, 195.0f, 2.2f);

    // Reference CPU whole-clip and streaming outputs (GPU explicitly disabled).
    {
        ore_cleaner_take * t = ore_cleaner_begin(c, owner, 0.0f, 0.0f, 2);
        CHECK(t != NULL, "cpu ref whole begin");
        if (t) {
            ore_cleaner_set_gpu_enabled(t, 0);
            CHECK(!ore_cleaner_uses_gpu(t), "gpu disabled must report 0");
            CHECK(ore_cleaner_hear(t, clip, n) == ORE_OK && ore_cleaner_finish(t, ref_cpu) == ORE_OK,
                  "cpu ref whole run");
            ore_cleaner_forget(t);
        }
        t = ore_cleaner_begin(c, owner, 2.0f, 1.0f, 2);
        CHECK(t != NULL, "cpu ref stream begin");
        if (t) {
            ore_cleaner_set_gpu_enabled(t, 0);
            for (int at = 0; at < n; at += 1600) {
                const int ch = n - at < 1600 ? n - at : 1600;
                CHECK(ore_cleaner_hear(t, clip + at, ch) == ORE_OK, "cpu ref stream hear");
            }
            CHECK(ore_cleaner_finish(t, ref_stream_cpu) == ORE_OK, "cpu ref stream finish");
            ore_cleaner_forget(t);
        }
    }

    // 1. Whole-clip abort at each poll point (both CPU and default/GPU paths).
    for (int gpu = 0; gpu <= 1; ++gpu) {
        const int stops[] = { 1, 2, 3 };
        for (size_t k = 0; k < sizeof(stops) / sizeof(stops[0]); ++k) {
            abort_probe_t probe = { 0, stops[k] };
            ore_cleaner_take * t = ore_cleaner_begin(c, owner, 0.0f, 0.0f, 2);
            CHECK(t != NULL, "abort whole begin gpu=%d", gpu);
            if (t) {
                ore_cleaner_set_gpu_enabled(t, gpu);
                ore_cleaner_set_abort(t, test_abort_cb, &probe);
                CHECK(ore_cleaner_hear(t, clip, n) == ORE_OK, "abort whole hear");
                CHECK(ore_cleaner_finish(t, out) == ORE_ERR_ABORTED,
                      "abort whole gpu=%d stop_at=%d expected ABORTED (calls=%d)", gpu, stops[k], probe.calls);
                ore_cleaner_forget(t);
            }
            CHECK(live_allocs() == base_allocs, "abort whole gpu=%d stop_at=%d leaked %ld",
                  gpu, stops[k], live_allocs() - base_allocs);
        }
    }

    // 2. Streaming abort during hear(), followed by finish() seeing ABORTED.
    {
        abort_probe_t probe = { 0, 2 };
        ore_cleaner_take * t = ore_cleaner_begin(c, owner, 2.0f, 1.0f, 2);
        CHECK(t != NULL, "abort stream begin");
        if (t) {
            ore_cleaner_set_abort(t, test_abort_cb, &probe);
            ore_status st = ORE_OK;
            for (int at = 0; at < n && st == ORE_OK; at += 16000) {
                st = ore_cleaner_hear(t, clip + at, 16000);
            }
            CHECK(st == ORE_ERR_ABORTED, "abort stream hear expected ABORTED got %d", (int) st);
            CHECK(ore_cleaner_finish(t, out) == ORE_ERR_ABORTED, "abort stream finish expected ABORTED");
            ore_cleaner_forget(t);
        }
        CHECK(live_allocs() == base_allocs, "abort stream leaked %ld", live_allocs() - base_allocs);
    }

    // 2b. Streaming abort during hear(), followed by clearing abort, bumping threads,
    // and resuming remaining audio + finish() produces the exact streaming reference!
    {
        abort_probe_t probe = { 0, 2 };
        ore_cleaner_take * t = ore_cleaner_begin(c, owner, 2.0f, 1.0f, 1);
        CHECK(t != NULL, "resumable abort stream begin");
        if (t) {
            ore_cleaner_set_gpu_enabled(t, 0);
            ore_cleaner_set_abort(t, test_abort_cb, &probe);
            ore_status st = ORE_OK;
            int at = 0;
            for (; at < n && st == ORE_OK; at += 16000) {
                st = ore_cleaner_hear(t, clip + at, 16000);
            }
            CHECK(st == ORE_ERR_ABORTED, "resumable abort expected ABORTED got %d", (int) st);
            ore_cleaner_set_abort(t, NULL, NULL);
            ore_cleaner_set_threads(t, 2);
            st = ORE_OK;
            for (; at < n && st == ORE_OK; at += 16000) {
                st = ore_cleaner_hear(t, clip + at, 16000);
            }
            CHECK(st == ORE_OK, "resumed hear failed (%d)", (int) st);
            CHECK(ore_cleaner_finish(t, out) == ORE_OK, "resumed finish failed");
            const float diff = max_abs_diff(ref_stream_cpu, out, n);
            CHECK(diff < 1e-5f, "resumed stream vs uninterrupted diverged (%g)", diff);
            ore_cleaner_forget(t);
        }
        CHECK(live_allocs() == base_allocs, "resumable abort stream leaked %ld", live_allocs() - base_allocs);
    }

    // 3. Clearing abort callback (NULL) and running next take matches CPU ref.
    {
        abort_probe_t probe = { 0, 1 };
        ore_cleaner_take * t = ore_cleaner_begin(c, owner, 0.0f, 0.0f, 2);
        CHECK(t != NULL, "abort clear begin");
        if (t) {
            ore_cleaner_set_abort(t, test_abort_cb, &probe);
            ore_cleaner_set_abort(t, NULL, NULL);
            CHECK(ore_cleaner_hear(t, clip, n) == ORE_OK && ore_cleaner_finish(t, out) == ORE_OK,
                  "cleared abort run must succeed");
            CHECK(probe.calls == 0, "cleared abort callback must not fire");
            const float diff = max_abs_diff(ref_cpu, out, n);
            CHECK(diff < 5e-3f, "post-abort/gpu whole vs cpu diverged (%g)", diff);
            ore_cleaner_forget(t);
        }
        ore_cleaner_set_abort(NULL, test_abort_cb, &probe);
        ore_cleaner_set_gpu_enabled(NULL, 0);
        CHECK(!ore_cleaner_uses_gpu(NULL), "NULL uses_gpu must be 0");
    }

#if ORE_CLEANER_METAL
        // The graphics part is ready when the take begins, not at its first piece.
        {
            ore_cleaner *      fresh = ore_cleaner_test_open(scratch, sh);
            ore_cleaner_take * t     = fresh ? ore_cleaner_begin(fresh, owner, 2.0f, 1.0f, 2) : NULL;
            CHECK(t != NULL, "begin on a fresh cleaner");
            CHECK(!t || !ore_cleaner_metal_supported(fresh) || fresh->metal != NULL,
                  "the graphics part must be built while the take begins");
            ore_cleaner_forget(t);
            ore_cleaner_close(fresh);
        }
    // 4. Explicit Metal GPU whole-clip and streaming parity vs CPU reference.
    {
        ore_cleaner_take * t = ore_cleaner_begin(c, owner, 0.0f, 0.0f, 2);
        CHECK(t != NULL, "gpu whole begin");
        if (t) {
            CHECK(ore_cleaner_hear(t, clip, n) == ORE_OK && ore_cleaner_finish(t, out) == ORE_OK,
                  "gpu whole run");
            CHECK(ore_cleaner_uses_gpu(t), "expected Metal GPU cleaner to run on Apple Silicon");
            const float d = max_abs_diff(ref_cpu, out, n);
            CHECK(all_finite(out, n) && d < 5e-3f, "gpu whole vs cpu diff too large (%g)", d);
            ore_cleaner_forget(t);
        }
        t = ore_cleaner_begin(c, owner, 2.0f, 1.0f, 2);
        CHECK(t != NULL, "gpu stream begin");
        if (t) {
            for (int at = 0; at < n; at += 1600) {
                const int ch = n - at < 1600 ? n - at : 1600;
                CHECK(ore_cleaner_hear(t, clip + at, ch) == ORE_OK, "gpu stream hear");
            }
            CHECK(ore_cleaner_finish(t, out) == ORE_OK, "gpu stream finish");
            CHECK(ore_cleaner_uses_gpu(t), "expected Metal GPU streaming cleaner");
            const float d = max_abs_diff(ref_stream_cpu, out, n);
            CHECK(all_finite(out, n) && d < 5e-3f, "gpu stream vs cpu diff too large (%g)", d);
            ore_cleaner_forget(t);
        }
    }
#endif

    free(clip);
    free(ref_cpu);
    free(ref_stream_cpu);
    free(out);
    ore_cleaner_close(c);
    CHECK(live_allocs() == 0, "abort/gpu suite leaked %ld allocations", live_allocs());
}

int main(int argc, char ** argv) {
    alloc_mu_init();
    const char * scratch = (argc > 1 && argv[1][0] != '\0') ? argv[1] : "cleaner_selftest.bin";

    // Small shape with >= 4096-element tensors so CLEANER8 8-bit packing is exercised.
    const ore_cleaner_shape sh        = { 4, 16, 32, 2, 64, 16, 32, 16 };
    const int32_t           widths[4] = { 64, 64, 64, 65 };

    test_broken_files(scratch, &sh, widths);
    test_owner_and_boundaries(scratch, &sh, widths);
    test_streaming_equivalence(scratch, &sh, widths);
    test_wide_band(scratch, &sh);
    test_two_takes_at_once(scratch, &sh, widths);
    test_ten_minute_take(scratch);
    test_oom_paths(scratch, &sh, widths);
    test_reference_math(scratch);
    test_abort_and_gpu(scratch, &sh, widths);

    remove(scratch);
    if (g_failures != 0) {
        fprintf(stderr, "test_cleaner: %d failure(s)\n", g_failures);
        return 1;
    }
    printf("test_cleaner: ALL PASSED\n");
    return 0;
}
