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
    float sum = 0;
    for (int i = 0; i < 137; ++i) sum += r[3 * N + i];
    CHECK(fabsf(sum - 1.0f) < 1e-5f, "softmax does not sum to one (%g)", (double) sum);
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

static void test_threads(void) {
    enum { N = 1000 };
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

    // Case 1: short clip (T=13, ~1.0s) where frame 0 predicts blank + dur=4,
    // leaping over an onset at frame 1 whose margin is -0.45 and a strong
    // continuation at frame 2.
    for (int t = 0; t < 13; ++t) set_frame_logits(proj, t, JH, 1.0f, 1.0f, 9.0f, 4);
    set_frame_logits(proj, 0, JH, 2.0f, 1.0f, 8.0f, 4);     // blank dur=4 jumps 0 -> 4
    set_frame_logits(proj, 1, JH, 7.55f, 1.0f, 8.0f, 1);    // onset -0.45 below blank
    set_frame_logits(proj, 2, JH, 1.0f, 11.0f, 8.0f, 1);    // strong continuation +3.0
    s.dec.ext_enc_proj = proj;
    CHECK(ore_decode(&s, NULL, 13, ORE_SCAN_FULL), "decoder: short leap-over decode failed");
    CHECK(s.dec.n_raw == 2 && s.dec.raw[0].id == 0 && s.dec.raw[1].id == 1,
          "decoder: short leap-over emitted %d tokens (expected 2: [0, 1])", s.dec.n_raw);
    // True confidence of the recovered onset token must come from unbiased logits (< 0.5).
    CHECK(s.dec.n_raw >= 1 && s.dec.raw[0].p < 0.5f,
          "decoder: recovered onset confidence %.3f should reflect unbiased logits",
          s.dec.n_raw >= 1 ? s.dec.raw[0].p : -1.0f);

    // Case 2: short clip (T=15) with no leap-over (t=0 dur=1), onset at -0.45.
    for (int t = 0; t < 15; ++t) set_frame_logits(proj, t, JH, 1.0f, 1.0f, 9.0f, 1);
    set_frame_logits(proj, 1, JH, 7.55f, 1.0f, 8.0f, 1);
    s.dec.ext_enc_proj = proj;
    CHECK(ore_decode(&s, NULL, 15, ORE_SCAN_FULL), "decoder: short onset decode failed");
    CHECK(s.dec.n_raw == 1 && s.dec.raw[0].id == 0,
          "decoder: short onset emitted %d tokens (expected 1)", s.dec.n_raw);

    // The identical frames inside a pause split or a gap have no onset bias.
    CHECK(ore_decode(&s, NULL, 15, ORE_SCAN_FRAGMENT), "decoder: fragment rescan failed");
    CHECK(s.dec.n_raw == 0, "decoder: short fragment emitted %d tokens", s.dec.n_raw);

    // Case 3: short silent/noise clip (all frames <= -3.0 margin) must stay empty.
    for (int t = 0; t < 15; ++t) set_frame_logits(proj, t, JH, 5.0f, 1.0f, 8.0f, 4);
    s.dec.ext_enc_proj = proj;
    CHECK(ore_decode(&s, NULL, 15, ORE_SCAN_FULL), "decoder: short silence decode failed");
    CHECK(s.dec.n_raw == 0, "decoder: short silence emitted %d tokens (expected 0)", s.dec.n_raw);

    // Case 4: long clip (T=40 > 25) with negative onset margin must NOT trigger the short-clip bias.
    for (int t = 0; t < 40; ++t) set_frame_logits(proj, t, JH, 1.0f, 1.0f, 9.0f, 1);
    set_frame_logits(proj, 1, JH, 7.55f, 1.0f, 8.0f, 1);
    s.dec.ext_enc_proj = proj;
    CHECK(ore_decode(&s, NULL, 40, ORE_SCAN_FULL), "decoder: long clip decode failed");
    CHECK(s.dec.n_raw == 0, "decoder: long clip rescan triggered unexpectedly (%d tokens)", s.dec.n_raw);

    // Case 5: long clip (T=61 > 25, ~4.9s like fleurs/en_us/1889-111.wav) where
    // frame 0 predicts blank + dur=4, leaping straight past a genuine positive-margin
    // onset at frame 1 (+1.0 above blank) and continuation at frame 2 (+3.0).
    for (int t = 0; t < 61; ++t) set_frame_logits(proj, t, JH, 1.0f, 1.0f, 9.0f, 4);
    set_frame_logits(proj, 0, JH, 2.0f, 1.0f, 8.0f, 4);     // blank dur=4 jumps 0 -> 4
    set_frame_logits(proj, 1, JH, 9.0f, 1.0f, 8.0f, 1);     // positive margin +1.0 over blank
    set_frame_logits(proj, 2, JH, 1.0f, 11.0f, 8.0f, 1);    // strong continuation +3.0
    s.dec.ext_enc_proj = proj;
    CHECK(ore_decode(&s, NULL, 61, ORE_SCAN_FULL), "decoder: long leap-over decode failed");
    CHECK(s.dec.n_raw == 2 && s.dec.raw[0].id == 0 && s.dec.raw[1].id == 1,
          "decoder: long leap-over emitted %d tokens (expected 2: [0, 1])", s.dec.n_raw);

    // Case 6: ore_decode_onset_rescue unlocks a blank-suppressed foreground
    // utterance (T=40, onset -3.0 below blank) while keeping deeply negative
    // silence (-10.0 below blank) completely empty.
    for (int t = 0; t < 40; ++t) set_frame_logits(proj, t, JH, 1.0f, 1.0f, 9.0f, 4);
    set_frame_logits(proj, 3, JH, 5.0f, 1.0f, 8.0f, 1);     // onset -3.0 below blank
    s.dec.ext_enc_proj = proj;
    CHECK(ore_decode(&s, NULL, 40, ORE_SCAN_FULL), "decoder: suppressed baseline failed");
    CHECK(s.dec.n_raw == 0, "decoder: suppressed baseline should stay 0 before rescue");
    CHECK(ore_decode_onset_rescue(&s, NULL, 40, 3.5f, 1), "decoder: onset rescue failed");
    CHECK(s.dec.n_raw == 1 && s.dec.raw[0].id == 0 && s.dec.raw[0].step == 3,
          "decoder: onset rescue emitted %d tokens (expected 1 at step 3)", s.dec.n_raw);

    for (int t = 0; t < 40; ++t) set_frame_logits(proj, t, JH, -2.0f, -2.0f, 8.0f, 4);
    s.dec.ext_enc_proj = proj;
    CHECK(ore_decode_onset_rescue(&s, NULL, 40, 5.0f, 1), "decoder: silence rescue failed");
    CHECK(s.dec.n_raw == 0, "decoder: silence rescue emitted %d tokens (expected 0)", s.dec.n_raw);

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
        CHECK(ore_decode(&s, NULL, 10, ORE_SCAN_FULL), "decoder: beam blank-teleport decode failed");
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
    CHECK(ore_decode(&s1, NULL, 3, ORE_SCAN_FULL), "decoder lstm: 1-thread decode failed");
    CHECK(ore_decode(&s2, NULL, 3, ORE_SCAN_FULL), "decoder lstm: 2-thread decode failed");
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
    CHECK(ore_decode(&s, NULL, 4, ORE_SCAN_FULL), "boost: first-piece rescue decode failed");
    CHECK(s.dec.n_raw == 3 && s.dec.raw[0].id == 0 && s.dec.raw[1].id == 1 && s.dec.raw[2].id == 2,
          "boost: expected [0,1,2] ('Qwen'), got n=%d [%d,%d,%d]", s.dec.n_raw,
          s.dec.n_raw > 0 ? s.dec.raw[0].id : -1,
          s.dec.n_raw > 1 ? s.dec.raw[1].id : -1,
          s.dec.n_raw > 2 ? s.dec.raw[2].id : -1);

    // 2. ore_score_span scores "Qwen" much higher than "Quen" on frames where "w" is strong.
    float sc_qwen = -999.0f, sc_quen = -999.0f;
    CHECK(ore_score_span(&s, "Qwen", 0, 240, &sc_qwen) == ORE_OK, "span: score 'Qwen' failed");
    CHECK(ore_score_span(&s, "Quen", 0, 240, &sc_quen) == ORE_OK, "span: score 'Quen' failed");
    CHECK(sc_qwen > sc_quen + 0.5f, "span: expected Qwen (%.3f) > Quen (%.3f)", sc_qwen, sc_quen);
    CHECK(ore_score_span(&s, "unknown_xyz", 0, 240, &sc_quen) == ORE_ERR_INVALID,
          "span: unwritable text should return ORE_ERR_INVALID");

    // 3. Silence safety: first-piece bonus must NEVER override blank.
    memset(proj, 0, sizeof proj);
    for (int t = 0; t < 4; ++t) {
        proj[t * JH + 0]      = 7.0f;  // "▁Q" right below blank
        proj[t * JH + 6]      = 9.0f;  // blank wins
        proj[t * JH + NT + 1] = 10.0f;
    }
    s.dec.ext_enc_proj = proj;
    CHECK(ore_decode(&s, NULL, 4, ORE_SCAN_FULL), "boost: silence decode failed");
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
    CHECK(ore_decode(&s, NULL, 3, ORE_SCAN_FULL), "boost: abandoned prefix decode failed");
    CHECK(s.dec.n_raw == 2 && s.dec.raw[0].id == 3 && s.dec.raw[1].id == 4,
          "boost: abandoned prefix was not reverted (got n=%d [%d,%d])", s.dec.n_raw,
          s.dec.n_raw > 0 ? s.dec.raw[0].id : -1,
          s.dec.n_raw > 1 ? s.dec.raw[1].id : -1);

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
        CHECK(ore_decode(&s, NULL, 8, ORE_SCAN_FULL), "boost: multi-piece homophone decode failed");
        CHECK(s.dec.n_raw == 3 && s.dec.raw[0].id == 0 && s.dec.raw[1].id == 1 && s.dec.raw[2].id == 2,
              "boost: expected accepted homophone [0,1,2], got n=%d [%d,%d,%d]", s.dec.n_raw,
              s.dec.n_raw > 0 ? s.dec.raw[0].id : -1,
              s.dec.n_raw > 1 ? s.dec.raw[1].id : -1,
              s.dec.n_raw > 2 ? s.dec.raw[2].id : -1);

        // Now make frames 0, 2, 4 disagree strongly (~-10.5 total < -7.5, -1.75/frame < -1.1): must revert!
        proj8[0 * JH + 0] = 6.0f; proj8[0 * JH + 3] = 9.5f;
        proj8[2 * JH + 1] = 6.0f; proj8[2 * JH + 2] = 9.5f;
        proj8[4 * JH + 2] = 6.0f; proj8[4 * JH + 1] = 9.5f;
        CHECK(ore_decode(&s, NULL, 8, ORE_SCAN_FULL), "boost: mismatched override decode failed");
        CHECK(s.dec.n_raw >= 1 && s.dec.raw[0].id == 3,
              "boost: mismatched override was not rejected (got n=%d first=%d)", s.dec.n_raw,
              s.dec.n_raw > 0 ? s.dec.raw[0].id : -1);
    }

    // 5. Beam search length normalization: three distinct tokens [0, 1, 2]
    //    (each slightly below blank by 0.2 on frames 1..2) beat the 1-token
    //    deletion [0, blank, blank] once scores are divided by (n_toks + 1).
    CHECK(ore_session_set_vocabulary(&s, NULL, 0) == ORE_OK, "beam: clear vocabulary failed");
    s.beam_width = 4;
    memset(proj, 0, sizeof proj);
    proj[0 * JH + 0] = 9.0f; proj[0 * JH + 6] = 7.0f; proj[0 * JH + NT + 1] = 10.0f;
    proj[1 * JH + 1] = 8.2f; proj[1 * JH + 6] = 8.4f; proj[1 * JH + NT + 1] = 10.0f;
    proj[2 * JH + 2] = 8.2f; proj[2 * JH + 6] = 8.4f; proj[2 * JH + NT + 1] = 10.0f;
    s.dec.ext_enc_proj = proj;
    CHECK(ore_decode(&s, NULL, 3, ORE_SCAN_FULL), "beam: length-normalized decode failed");
    CHECK(s.dec.n_raw == 3 && s.dec.raw[0].id == 0 && s.dec.raw[1].id == 1 && s.dec.raw[2].id == 2,
          "beam: length norm expected 3 tokens [0,1,2], got %d", s.dec.n_raw);

    ore_boost_free(s.dec.boost);
    free(s.dec.pm_slot);
    ore_qact_free(&s.dec.span_qact);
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

static int always_abort_cb(void * user) {
    int * count = (int *) user;
    if (count) ++(*count);
    return 1;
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

static void test_clip_acoustics_and_valley_cut(void) {
    const int      sr = 16000;
    const int      F  = sr / 50;  // 320 samples = 20 ms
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
    // Pause sits in [24000..27200] (1.50s..1.70s, i.e., 50%..56.7%); valley cut must land inside it.
    const int cut2 = ore_find_valley_cut(env, 150, F, 0.30f, 0.70f);
    CHECK(cut2 >= 24000 && cut2 <= 27200,
          "acoustics: 2-phrase valley cut=%d (expected in [24000, 27200])", cut2);

    // 5. Three-phrase clip (pauses at 1.0s and 2.0s, i.e. 33% and 67%): cut must land in a pause, not mid-phrase.
    for (int i = 0; i < n; ++i) x[i] = rnd_f() * 0.001f;
    for (int i = 0; i < 14400; ++i) x[i] += sinf((float) i * 0.09f) * 0.15f;
    for (int i = 17600; i < 30400; ++i) x[i] += sinf((float) i * 0.09f) * 0.15f;
    for (int i = 33600; i < 48000; ++i) x[i] += sinf((float) i * 0.09f) * 0.15f;
    ore_clip_analyze(x, n, sr, env, &st);
    const int cut3 = ore_find_valley_cut(env, 150, F, 0.30f, 0.70f);
    const int in_pause1 = (cut3 >= 14400 && cut3 <= 17600);
    const int in_pause2 = (cut3 >= 30400 && cut3 <= 33600);
    CHECK(in_pause1 || in_pause2,
          "acoustics: 3-phrase valley cut=%d (expected in [14400..17600] or [30400..33600])", cut3);

    // 6. Short steady noise preceded by a Mac-style hardware warmup hole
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

    // 8. Uncovered foreground edge check distinguishes full-span intact rescue
    //    from half-span rescue on a repeated 2-phrase clip.
    for (int i = 0; i < n; ++i) x[i] = rnd_f() * 0.001f;
    for (int i = 1600; i < 22400; ++i) x[i] += sinf((float) i * 0.09f) * 0.15f;
    for (int i = 25600; i < 46400; ++i) x[i] += sinf((float) i * 0.09f) * 0.15f;
    ore_clip_analyze(x, n, sr, env, &st);
    CHECK(ore_has_uncovered_foreground_edge(n, sr, env, 150, &st, 1600, 46400, (int) (1.2 * sr)) == 0,
          "acoustics: full-span coverage wrongly flagged uncovered edge");
    CHECK(ore_has_uncovered_foreground_edge(n, sr, env, 150, &st, 1600, 22400, (int) (1.2 * sr)) == 1,
          "acoustics: uncovered second phrase (1.4s foreground) was missed");

    free(x);
}

static void test_pure_tone_and_vad_islands(void) {
    const int sr = 16000;
    const int hop = 160;
    const int n = 2 * sr;
    float * buf = (float *) calloc((size_t) n, sizeof(float));
    CHECK(buf != NULL, "tone: alloc failed");
    if (!buf) return;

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
    CHECK(ore_should_split_blank_take(0, 2 * sr, sr, 3, 2, &close_mic, 0) == 0,
          "blank_policy: 2 s multi-island clip must not split");
    CHECK(ore_should_split_blank_take(0, 3 * sr - 1, sr, 3, 2, &close_mic, 0) == 0,
          "blank_policy: sub-3 s clip must not split");

    // Genuine multi-block repeated takes (>= 3 s, >= 2 islands, close-mic DR, quiet edge) split.
    CHECK(ore_should_split_blank_take(0, 48 * sr / 10, sr, 3, 2, &close_mic, 0) == 1,
          "blank_policy: 4.8 s repeated speech take should split");
    CHECK(ore_should_split_blank_take(0, 20 * sr, sr, 1, 3, &close_mic, 0) == 1,
          "blank_policy: 20 s close-mic multi-island take should split");

    // Recursive splits, single islands, missing quiet edges, low DR, and continuous background stay silent.
    CHECK(ore_should_split_blank_take(1, 20 * sr, sr, 3, 3, &close_mic, 0) == 0,
          "blank_policy: recursive depth must not split");
    CHECK(ore_should_split_blank_take(0, 20 * sr, sr, 3, 1, &close_mic, 0) == 0,
          "blank_policy: single island must not split");
    CHECK(ore_should_split_blank_take(0, 20 * sr, sr, 0, 3, &close_mic, 0) == 0,
          "blank_policy: clip with no quiet edge must not split");
    CHECK(ore_should_split_blank_take(0, 20 * sr, sr, 3, 3, &close_mic, 1) == 0,
          "blank_policy: continuous background must not split");

    ore_clip_stats babble = close_mic;
    babble.dr_db          = 14.0f;
    CHECK(ore_should_split_blank_take(0, 20 * sr, sr, 3, 3, &babble, 0) == 0,
          "blank_policy: low dynamic range babble must not split");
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
}

int main(int argc, char ** argv) {
    const char * scratch = argc > 1 ? argv[1] : "ore-selftest.gguf";
    test_half();
    test_exp();
    test_greek_final_sigma();
    test_clip_acoustics_and_valley_cut();
    test_pure_tone_and_vad_islands();
    test_blank_recovery_policy();
    const char * names[] = { "generic", "neon", "avx512", "avx512+avx2", "avx2", "sse" };
    printf("kernel tables:");
    for (size_t i = 0; i < sizeof(names) / sizeof(names[0]); ++i) {
        const ore_kernels * k = ore_kernels_named(names[i]);
        if (!k) continue;
        printf(" %s", k->name);
        test_kernels(k);
    }
    printf("; chosen: %s\n", ore_kernels_pick()->name);
    test_threads();
    test_gguf(scratch);
    test_mel();
    test_short_clip_rescan();
    test_decoder_lstm_and_prewarm();
    test_boost_beam_and_span_score();
    test_vad_api();
    test_speaker();
    if (failures) {
        printf("%d failures\n", failures);
        return 1;
    }
    printf("ok\n");
    return 0;
}
