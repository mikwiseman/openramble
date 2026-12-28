// second_bench.c - synthetic true-shape benchmark & profiler for Voice 5.1,
// Ear (Zapformer-RNNT), and Scribe (Cohere v2 Q3_K) on x86-64 CPUs.
//
// Generates made-up GGUF weight files of true model widths (all layers where
// memory/disk allow, else a representative subset larger than L3 cache, scaled
// linearly to full layer count), runs through the real engine APIs on 1, 2,
// and 4 threads, records median & best wall time plus CPU time and memory,
// and deletes temporary files as soon as each model finishes.
#include "ore.h"
#include "ore_ear.h"
#include "ore_scribe.h"
#include "ore_second_stream.h"
#include "../src/ore_base.h"
#include "../src/ore_ear_internal.h"
#include "../src/ore_scribe_internal.h"
#include "../src/ore_kernels.h"
#include "tools.h"

ore_session * ore_session_open_kernels(const ore_model * model, int threads, const char * kernels);

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

// ---- timers, memory, load --------------------------------------------------

static double cpu_now_ms(void) {
    struct timespec t;
    clock_gettime(CLOCK_PROCESS_CPUTIME_ID, &t);
    return (double) t.tv_sec * 1e3 + (double) t.tv_nsec * 1e-6;
}

static double proc_status_mb(const char * key) {
    FILE * f = fopen("/proc/self/status", "r");
    if (!f) return 0.0;
    char   line[256];
    double mb = 0.0;
    const size_t klen = strlen(key);
    while (fgets(line, sizeof(line), f)) {
        if (strncmp(line, key, klen) == 0) {
            unsigned long kb = 0;
            if (sscanf(line + klen, "%lu", &kb) == 1) mb = (double) kb / 1024.0;
            break;
        }
    }
    fclose(f);
    return mb;
}

static double proc_private_mb(void) {
    FILE * f = fopen("/proc/self/statm", "r");
    if (!f) return 0.0;
    long total = 0, res = 0, sh = 0;
    const int got = fscanf(f, "%ld %ld %ld", &total, &res, &sh);
    fclose(f);
    return got == 3 ? (double) (res - sh) * (double) sysconf(_SC_PAGESIZE) / (1024.0 * 1024.0) : 0.0;
}

static void print_loadavg(void) {
    FILE * f = fopen("/proc/loadavg", "r");
    char   buf[128] = "unknown";
    if (f) {
        if (fgets(buf, sizeof(buf), f)) buf[strcspn(buf, "\r\n")] = 0;
        fclose(f);
    }
    printf("loadavg: %s | kernels: %s\n", buf, ore_kernels_pick()->name);
}

static double median_of(double * a, int n) {
    double tmp[64];
    if (n > 64) n = 64;
    memcpy(tmp, a, (size_t) n * sizeof(double));
    qsort(tmp, (size_t) n, sizeof(double), cmp_double);
    return (n & 1) ? tmp[n / 2] : 0.5 * (tmp[n / 2 - 1] + tmp[n / 2]);
}

static double min_of(const double * a, int n) {
    double m = a[0];
    for (int i = 1; i < n; ++i) {
        if (a[i] < m) m = a[i];
    }
    return m;
}

// ---- deterministic RNG and audio -------------------------------------------

static uint32_t g_rng = 0x2545f491u;
static uint32_t rnd_u32(void) {
    g_rng = g_rng * 1664525u + 1013904223u;
    return g_rng >> 8;
}
static float rnd_f(void) {
    float s = 0.0f;
    for (int i = 0; i < 4; ++i) s += (float) rnd_u32() * (1.0f / 16777216.0f);
    return (s - 2.0f) * 1.7f;
}

static float * make_clip(int n_samples) {
    float * p = (float *) malloc((size_t) n_samples * sizeof(float));
    if (!p) exit(1);
    uint32_t saved = g_rng;
    g_rng = 0x3ade68b1u;
    double a = 0.0;
    for (int i = 0; i < n_samples; ++i) {
        a += 2.0 * M_PI * (200.0 + 150.0 * sin(i / 2300.0)) / 16000.0;
        p[i] = (float) ((0.2 * sin(a) + 0.1 * sin(3.0 * a)) * (0.5 + 0.5 * sin(i / 900.0)) + 0.01 * rnd_f());
    }
    g_rng = saved;
    return p;
}

// ---- streaming GGUF writer -------------------------------------------------

typedef struct {
    uint8_t * p;
    size_t    n, cap;
} bytebuf;

static void bb_put(bytebuf * b, const void * src, size_t n) {
    if (b->n + n > b->cap) {
        size_t cap = b->cap ? b->cap * 2 : 4096;
        while (cap < b->n + n) cap *= 2;
        b->p = (uint8_t *) realloc(b->p, cap);
        if (!b->p) exit(1);
        b->cap = cap;
    }
    memcpy(b->p + b->n, src, n);
    b->n += n;
}
static void bb_u32(bytebuf * b, uint32_t v) { bb_put(b, &v, 4); }
static void bb_i32(bytebuf * b, int32_t v)  { bb_put(b, &v, 4); }
static void bb_u64(bytebuf * b, uint64_t v) { bb_put(b, &v, 8); }
static void bb_f32(bytebuf * b, float v)    { bb_put(b, &v, 4); }
static void bb_u8(bytebuf * b, uint8_t v)   { bb_put(b, &v, 1); }
static void bb_str(bytebuf * b, const char * s) {
    const size_t n = strlen(s);
    bb_u64(b, n);
    bb_put(b, s, n);
}
static void kv_str(bytebuf * b, uint64_t * nkv, const char * k, const char * v) {
    bb_str(b, k); bb_u32(b, 8); bb_str(b, v); ++(*nkv);
}
static void kv_u32(bytebuf * b, uint64_t * nkv, const char * k, uint32_t v) {
    bb_str(b, k); bb_u32(b, 4); bb_u32(b, v); ++(*nkv);
}
static void kv_i32(bytebuf * b, uint64_t * nkv, const char * k, int32_t v) {
    bb_str(b, k); bb_u32(b, 5); bb_i32(b, v); ++(*nkv);
}
static void kv_f32(bytebuf * b, uint64_t * nkv, const char * k, float v) {
    bb_str(b, k); bb_u32(b, 6); bb_f32(b, v); ++(*nkv);
}
static void kv_bool(bytebuf * b, uint64_t * nkv, const char * k, int v) {
    bb_str(b, k); bb_u32(b, 7); bb_u8(b, v ? 1 : 0); ++(*nkv);
}

typedef struct {
    char     name[96];
    uint32_t n_dims;
    uint64_t dims[4];
    uint32_t type;
    size_t   bytes;
    double   spread;
    double   level;
    int      special;  // 0=normal, 1=hann320, 2=melfb64, 3=ear_out_b, 4=ear_out_norm, 5=tdt_out_b
} tspec;

typedef struct {
    tspec *  t;
    int      n, cap;
} tlist;

static size_t calc_bytes(uint32_t type, uint64_t nelem) {
    switch (type) {
        case ORE_T_F32:  return (size_t) nelem * 4;
        case ORE_T_F16:  return (size_t) nelem * 2;
        case ORE_T_Q8_0: return (size_t) (nelem / 32) * 34;
        case ORE_T_Q4_K: return (size_t) (nelem / 256) * 144;
        case ORE_T_Q3_K: return (size_t) (nelem / 256) * 110;
        case ORE_T_Q6_K: return (size_t) (nelem / 256) * 210;
        default: exit(2);
    }
}

static void tl_add(tlist * tl, const char * name, uint32_t nd, uint64_t d0, uint64_t d1, uint64_t d2, uint64_t d3,
                   uint32_t type, double spread, double level, int special) {
    if (tl->n == tl->cap) {
        tl->cap = tl->cap ? tl->cap * 2 : 512;
        tl->t   = (tspec *) realloc(tl->t, (size_t) tl->cap * sizeof(tspec));
        if (!tl->t) exit(1);
    }
    tspec * s = &tl->t[tl->n++];
    memset(s, 0, sizeof(*s));
    snprintf(s->name, sizeof(s->name), "%s", name);
    s->n_dims  = nd;
    s->dims[0] = d0; s->dims[1] = d1 ? d1 : 1; s->dims[2] = d2 ? d2 : 1; s->dims[3] = d3 ? d3 : 1;
    if (type == ORE_T_Q4_K && (d0 % 256 != 0)) type = ORE_T_Q8_0;
    s->type    = type;
    uint64_t ne = 1;
    for (uint32_t i = 0; i < nd; ++i) ne *= s->dims[i];
    s->bytes   = calc_bytes(type, ne);
    s->spread  = spread;
    s->level   = level;
    s->special = special;
}

// Fast block-patterned tensor filler (deterministic, varied scales & bits, tiny RAM).
static void write_tensor_data(FILE * f, const tspec * s, uint32_t seed) {
    enum { CHUNK = 262144 };  // 256 KB buffer
    uint8_t * buf = (uint8_t *) malloc(CHUNK);
    if (!buf) exit(1);
    uint32_t st = seed ^ 0x9e3779b9u;
#define NEXT_U32() (st = st * 1664525u + 1013904223u)
    if (s->special == 1) {  // hann 320
        float w[320];
        for (int i = 0; i < 320; ++i) w[i] = (float) (0.5 - 0.5 * cos(2.0 * M_PI * i / 320.0));
        fwrite(w, 1, sizeof(w), f);
        free(buf); return;
    }
    if (s->special == 2) {  // mel fb 161 x 64
        float * fb = (float *) malloc(161 * 64 * sizeof(float));
        for (int b = 0; b < 64; ++b)
            for (int k = 0; k < 161; ++k) fb[b * 161 + k] = (float) fmax(0.0, 1.0 - fabs(k - 2.5 * b - 1.0) / 2.5);
        fwrite(fb, 1, 161 * 64 * sizeof(float), f);
        free(fb); free(buf); return;
    }
    if (s->special == 4) {  // ear out.norm
        const float on[2] = { 0.9f, 1e-3f };
        fwrite(on, 1, 8, f);
        free(buf); return;
    }

    size_t rem = s->bytes;
    if (s->type == ORE_T_F32) {
        size_t total = s->bytes / 4, pos = 0;
        while (pos < total) {
            size_t cnt = ORE_MIN(total - pos, (size_t) (CHUNK / 4));
            float * fp = (float *) buf;
            for (size_t i = 0; i < cnt; ++i) {
                float u = ((float) (NEXT_U32() >> 8) * (1.0f / 16777216.0f) - 0.5f) * 2.0f;
                fp[i]   = (float) (s->level + s->spread * u);
            }
            if (s->special == 3 && pos + cnt == total) fp[cnt - 1] = 1.66f;      // ear blank bias (~3-4 pieces/s)
            if (s->special == 5 && pos + cnt >= total - 6) {                     // parakeet TDT blank + dur
                for (size_t i = 0; i < cnt; ++i) {
                    size_t idx = pos + i;
                    if (idx == total - 6) fp[i] = 4.0f;  // blank
                    if (idx == total - 4) fp[i] = 3.0f;  // dur=1
                }
            }
            fwrite(buf, 4, cnt, f);
            pos += cnt;
        }
    } else if (s->type == ORE_T_F16) {
        size_t total = s->bytes / 2, pos = 0;
        while (pos < total) {
            size_t cnt = ORE_MIN(total - pos, (size_t) (CHUNK / 2));
            uint16_t * hp = (uint16_t *) buf;
            for (size_t i = 0; i < cnt; ++i) {
                float u = ((float) (NEXT_U32() >> 8) * (1.0f / 16777216.0f) - 0.5f) * 2.0f;
                hp[i]   = ore_f32_to_f16((float) (s->level + s->spread * u));
            }
            fwrite(buf, 2, cnt, f);
            pos += cnt;
        }
    } else if (s->type == ORE_T_Q8_0) {
        const uint16_t d = ore_f32_to_f16((float) (s->spread / 42.0));
        const size_t blk_per = CHUNK / 34;
        size_t nblk = s->bytes / 34;
        while (nblk > 0) {
            size_t cnt = ORE_MIN(nblk, blk_per);
            for (size_t b = 0; b < cnt; ++b) {
                uint8_t * p = buf + b * 34;
                memcpy(p, &d, 2);
                for (int i = 0; i < 32; ++i) p[2 + i] = (uint8_t) (int8_t) ((int) (NEXT_U32() % 201) - 100);
            }
            fwrite(buf, 34, cnt, f);
            nblk -= cnt;
        }
    } else if (s->type == ORE_T_Q4_K) {
        const uint16_t d = ore_f32_to_f16((float) (s->spread / 220.0));
        const uint16_t m = ore_f32_to_f16((float) (s->spread / 30.0));
        const size_t blk_per = CHUNK / 144;
        size_t nblk = s->bytes / 144;
        while (nblk > 0) {
            size_t cnt = ORE_MIN(nblk, blk_per);
            for (size_t b = 0; b < cnt; ++b) {
                uint8_t * p = buf + b * 144;
                memcpy(p, &d, 2);
                memcpy(p + 2, &m, 2);
                for (int i = 4; i < 144; ++i) p[i] = (uint8_t) (NEXT_U32() >> 24);
                for (int i = 4; i < 12; ++i) p[i] = (uint8_t) ((p[i] & 0xc0u) | 48u);
                for (int i = 12; i < 16; ++i) p[i] = 0x33u;
            }
            fwrite(buf, 144, cnt, f);
            nblk -= cnt;
        }
    } else if (s->type == ORE_T_Q3_K) {
        const uint16_t d = ore_f32_to_f16((float) (s->spread / 35.0));
        const size_t blk_per = CHUNK / 110;
        size_t nblk = s->bytes / 110;
        while (nblk > 0) {
            size_t cnt = ORE_MIN(nblk, blk_per);
            for (size_t b = 0; b < cnt; ++b) {
                uint8_t * p = buf + b * 110;
                for (int i = 0; i < 108; ++i) p[i] = (uint8_t) (NEXT_U32() >> 24);
                memcpy(p + 108, &d, 2);
            }
            fwrite(buf, 110, cnt, f);
            nblk -= cnt;
        }
    } else if (s->type == ORE_T_Q6_K) {
        const uint16_t d = ore_f32_to_f16((float) (s->spread / 900.0));
        const size_t blk_per = CHUNK / 210;
        size_t nblk = s->bytes / 210;
        while (nblk > 0) {
            size_t cnt = ORE_MIN(nblk, blk_per);
            for (size_t b = 0; b < cnt; ++b) {
                uint8_t * p = buf + b * 210;
                for (int i = 0; i < 208; ++i) p[i] = (uint8_t) (NEXT_U32() >> 24);
                memcpy(p + 208, &d, 2);
            }
            fwrite(buf, 210, cnt, f);
            nblk -= cnt;
        }
    }
    (void) rem;
#undef NEXT_U32
    free(buf);
}

static size_t write_gguf_file(const char * path, const bytebuf * kv, uint64_t nkv, const tlist * tl, uint32_t align) {
    FILE * f = fopen(path, "wb");
    if (!f) { perror(path); exit(1); }
    bytebuf hdr = { 0 };
    bb_put(&hdr, "GGUF", 4);
    bb_u32(&hdr, 3);
    bb_u64(&hdr, (uint64_t) tl->n);
    bb_u64(&hdr, nkv);
    bb_put(&hdr, kv->p, kv->n);
    uint64_t at = 0;
    for (int i = 0; i < tl->n; ++i) {
        const tspec * s = &tl->t[i];
        bb_str(&hdr, s->name);
        bb_u32(&hdr, s->n_dims);
        for (uint32_t d = 0; d < s->n_dims; ++d) bb_u64(&hdr, s->dims[d]);
        bb_u32(&hdr, s->type);
        bb_u64(&hdr, at);
        at += ((uint64_t) s->bytes + align - 1) / align * align;
    }
    uint8_t zero[64] = { 0 };
    const size_t hpad = (align - hdr.n % align) % align;
    bb_put(&hdr, zero, hpad);
    fwrite(hdr.p, 1, hdr.n, f);
    size_t total = hdr.n;
    free(hdr.p);
    for (int i = 0; i < tl->n; ++i) {
        write_tensor_data(f, &tl->t[i], (uint32_t) (i * 2654435761u + 17u));
        const size_t pad = (align - tl->t[i].bytes % align) % align;
        if (pad) fwrite(zero, 1, pad, f);
        total += tl->t[i].bytes + pad;
    }
    fclose(f);
    return total;
}

// ---- synthetic Ear (GigaAM Multilingual v2 Zapformer-RNNT) -----------------

typedef struct {
    int width, head, hidden, pieces, per_frame;
    int c1, c2, c3, mid;
    int stacks, d[4], layers[4], full_layers[4], pair[4], taps[4], up[4];
    uint32_t type;
} ear_cfg;

static size_t build_ear_gguf(const char * path, const ear_cfg * c) {
    tlist tl = { 0 };
    char  n[96];
#define ADD1(nm, a, ty, sp, lv, spc) tl_add(&tl, nm, 1, a, 1, 1, 1, ty, sp, lv, spc)
#define ADD2(nm, a, b, ty, sp, lv)   tl_add(&tl, nm, 2, a, b, 1, 1, ty, sp, lv, 0)
#define ADDLIN(nm, a, b, ty) do { \
    snprintf(n, sizeof(n), "%s.w", nm); ADD2(n, a, b, ty, 1.0 / sqrt((double)(a)), 0.0); \
    snprintf(n, sizeof(n), "%s.b", nm); ADD1(n, b, ORE_T_F32, 0.05, 0.0, 0); \
} while (0)

    ADD1("mel.window", 320, ORE_T_F32, 0.0, 0.0, 1);
    tl_add(&tl, "mel.fb", 2, 161, 64, 1, 1, ORE_T_F32, 0.0, 0.0, 2);
    ADDLIN("fe.c1", 9, c->c1, ORE_T_F32);
    ADDLIN("fe.c2", 9 * c->c1, c->c2, ORE_T_F32);
    ADDLIN("fe.c3", 9 * c->c2, c->c3, ORE_T_F32);
    ADD2("fe.cd.w", c->c3, 9, ORE_T_F32, 1.0 / sqrt((double) c->c3), 0.0);
    ADD1("fe.cd.b", c->c3, ORE_T_F32, 0.05, 0.0, 0);
    ADDLIN("fe.cp1", c->c3, c->mid, ORE_T_F32);
    ADDLIN("fe.cp2", c->mid, c->c3, ORE_T_F32);
    ADDLIN("fe.out", 15 * c->c3, c->width, c->type);
    ADD2("lang.emb", 128, 3, ORE_T_F32, 0.2, 0.0);

    int l = 0;
    for (int s = 0; s < c->stacks; ++s) {
        const int d = c->d[s], up = c->up[s], in = c->width * c->pair[s];
        snprintf(n, sizeof(n), "s%d.proj", s); ADD2(n, in, d, c->type, 1.0 / sqrt((double) in), 0.0);
        snprintf(n, sizeof(n), "s%d.back", s); ADD2(n, d, in, c->type, 1.0 / sqrt((double) d), 0.0);
        snprintf(n, sizeof(n), "s%d.rs", s);   ADD1(n, c->layers[s] + 1, ORE_T_F32, 0.05, 0.5, 0);
        snprintf(n, sizeof(n), "s%d.in", s);   ADD1(n, 1, ORE_T_F32, 0.0, 0.7, 0);
        for (int i = 0; i < c->layers[s]; ++i, ++l) {
            char p[48];
            snprintf(p, sizeof(p), "l%d.ff1a", l); ADDLIN(p, d, up, c->type);
            snprintf(p, sizeof(p), "l%d.ff1b", l); ADDLIN(p, up, d, c->type);
            snprintf(p, sizeof(p), "l%d.ff2a", l); ADDLIN(p, d, up, c->type);
            snprintf(p, sizeof(p), "l%d.ff2b", l); ADDLIN(p, up, d, c->type);
            snprintf(p, sizeof(p), "l%d.qk", l);   ADDLIN(p, d, 2 * d, c->type);
            snprintf(p, sizeof(p), "l%d.vg", l);   ADDLIN(p, d, 3 * d, c->type);
            snprintf(p, sizeof(p), "l%d.ao", l);   ADDLIN(p, d, d, c->type);
            snprintf(p, sizeof(p), "l%d.ca", l);   ADDLIN(p, d, 2 * d, c->type);
            snprintf(p, sizeof(p), "l%d.cb", l);   ADDLIN(p, d, d, c->type);
            snprintf(n, sizeof(n), "l%d.an", l);   ADD1(n, d, ORE_T_F32, 0.1, 1.0, 0);
            snprintf(n, sizeof(n), "l%d.no", l);   ADD1(n, d, ORE_T_F32, 0.1, 1.0, 0);
            snprintf(n, sizeof(n), "l%d.wm", l);   ADD1(n, d, ORE_T_F32, 0.1, 0.0, 0);
            snprintf(n, sizeof(n), "l%d.dw.w", l); ADD2(n, d, c->taps[s], ORE_T_F32, 0.3, 0.0);
            snprintf(n, sizeof(n), "l%d.dw.b", l); ADD1(n, d, ORE_T_F32, 0.05, 0.0, 0);
            snprintf(n, sizeof(n), "film.%d.w", l); ADD2(n, 128, 2 * d, ORE_T_F32, 0.02, 0.0);
            snprintf(n, sizeof(n), "film.%d.b", l); ADD1(n, 2 * d, ORE_T_F32, 0.05, 0.0, 0);
        }
    }
    ADD1("out.norm", 2, ORE_T_F32, 0.0, 0.0, 4);
    ADDLIN("fuse.a", c->width, 2 * c->width, c->type);
    ADD2("fuse.a.lang", 128, 2 * c->width, ORE_T_F32, 0.03, 0.0);
    ADDLIN("fuse.b", 2 * c->width, c->width, c->type);
    const int h = c->hidden, v = c->pieces + 1;
    ADD2("e2e.embed", h, v, ORE_T_F32, 0.5, 0.0);
    ADD2("e2e.wx", h, 4 * h, ORE_T_F32, 0.1, 0.0);
    ADD2("e2e.wh", h, 4 * h, ORE_T_F32, 0.1, 0.0);
    ADD1("e2e.wb", 4 * h, ORE_T_F32, 0.05, 0.0, 0);
    ADD2("e2e.pred.w", h, h, ORE_T_F32, 0.005, 0.0);
    ADD1("e2e.pred.b", h, ORE_T_F32, 0.01, 0.0, 0);
    ADDLIN("e2e.enc", c->width, h, ORE_T_F32);
    ADD2("e2e.out.w", h, v, ORE_T_F32, 0.04, 0.0);
    ADD1("e2e.out.b", v, ORE_T_F32, 0.05, 0.0, 3);

    bytebuf  kv  = { 0 };
    uint64_t nkv = 0;
    kv_str(&kv, &nkv, "general.architecture", "zapformer-rnnt");
    kv_u32(&kv, &nkv, "general.alignment", 64);
    kv_u32(&kv, &nkv, "attention.head", (uint32_t) c->head);
    kv_u32(&kv, &nkv, "e2e.per_frame", (uint32_t) c->per_frame);
    bb_str(&kv, "e2e.pieces"); bb_u32(&kv, 9); bb_u32(&kv, 8); bb_u64(&kv, (uint64_t) c->pieces);
    for (int i = 0; i < c->pieces; ++i) {
        char s[16];
        snprintf(s, sizeof(s), "%sp%d", (i & 1) ? "" : "\xe2\x96\x81", i);
        bb_str(&kv, s);
    }
    ++nkv;
    bb_str(&kv, "e2e.types"); bb_u32(&kv, 9); bb_u32(&kv, 5); bb_u64(&kv, (uint64_t) c->pieces);
    for (int i = 0; i < c->pieces; ++i) bb_u32(&kv, 1);
    ++nkv;

    const size_t sz = write_gguf_file(path, &kv, nkv, &tl, 64);
    free(kv.p);
    free(tl.t);
    return sz;
#undef ADD1
#undef ADD2
#undef ADDLIN
}

// ---- synthetic Scribe (Cohere Transcribe 2.0 cohere_v2) --------------------

typedef struct {
    int ch, width, heads, head, wide, taps, layers, full_layers;
    int w_width, w_heads, w_kv, w_head, w_wide, writers, full_writers, words;
    int max_length;
    uint32_t type;
} scribe_cfg;

static size_t build_scribe_gguf(const char * path, const scribe_cfg * c) {
    tlist tl = { 0 };
    char  n[128];
    const uint32_t half = c->type == ORE_T_Q3_K ? ORE_T_Q4_K : c->type;
#define S_ADD1(nm, a, ty, sp, lv)       tl_add(&tl, nm, 1, a, 1, 1, 1, ty, sp, lv, 0)
#define S_ADD2(nm, a, b, ty, sp, lv)    tl_add(&tl, nm, 2, a, b, 1, 1, ty, sp, lv, 0)
#define S_ADD4(nm, a, b, cc, e, ty, sp) tl_add(&tl, nm, 4, a, b, cc, e, ty, sp, 0.0, 0)
#define S_LIN(w, p, a, b, ty, bias) do { \
    snprintf(n, sizeof(n), "%s%s.weight", w, p); S_ADD2(n, a, b, ty, 1.0 / sqrt((double)(a)), 0.0); \
    if (bias) { snprintf(n, sizeof(n), "%s%s.bias", w, p); S_ADD1(n, b, ORE_T_F32, 0.05, 0.0); } \
} while (0)

    S_ADD4("enc.pre_encode.conv.0.weight", 3, 3, 1, c->ch, ORE_T_F32, 0.3);
    S_ADD1("enc.pre_encode.conv.0.bias", c->ch, ORE_T_F32, 0.05, 0.0);
    for (int i = 0; i < 2; ++i) {
        snprintf(n, sizeof(n), "enc.pre_encode.conv.%d.weight", 2 + 3 * i); S_ADD4(n, 3, 3, 1, c->ch, ORE_T_F32, 0.3);
        snprintf(n, sizeof(n), "enc.pre_encode.conv.%d.bias", 2 + 3 * i);   S_ADD1(n, c->ch, ORE_T_F32, 0.05, 0.0);
        snprintf(n, sizeof(n), "enc.pre_encode.conv.%d.weight", 3 + 3 * i); S_ADD4(n, 1, 1, c->ch, c->ch, ORE_T_F32, 0.3);
        snprintf(n, sizeof(n), "enc.pre_encode.conv.%d.bias", 3 + 3 * i);   S_ADD1(n, c->ch, ORE_T_F32, 0.05, 0.0);
    }
    S_LIN("enc.pre_encode.out", "", 16 * c->ch, c->width, c->type, 1);

    for (int i = 0; i < c->layers; ++i) {
        const int d = c->width, a = c->heads * c->head;
        char b[48], f[64];
        snprintf(b, sizeof(b), "enc.blocks.%d.", i);
        for (int k = 1; k <= 2; ++k) {
            snprintf(n, sizeof(n), "%snorm_ff%d.weight", b, k); S_ADD1(n, d, ORE_T_F32, 0.1, 1.0);
            snprintf(f, sizeof(f), "%sff%d.", b, k);
            S_LIN(f, "gate_proj", d, c->wide, c->type, 1);
            S_LIN(f, "up_proj", d, c->wide, c->type, 1);
            S_LIN(f, "down_proj", c->wide, d, c->type, 1);
        }
        snprintf(n, sizeof(n), "%snorm_attn.weight", b);   S_ADD1(n, d, ORE_T_F32, 0.1, 1.0);
        S_LIN(b, "attn.linear_q", d, a, c->type, 0);
        S_LIN(b, "attn.linear_k", d, a, c->type, 0);
        S_LIN(b, "attn.linear_v", d, a, c->type, 0);
        S_LIN(b, "attn.linear_out", a, d, half, 1);
        snprintf(n, sizeof(n), "%sattn.q_norm.weight", b); S_ADD1(n, c->head, ORE_T_F32, 0.1, 1.0);
        snprintf(n, sizeof(n), "%sattn.k_norm.weight", b); S_ADD1(n, c->head, ORE_T_F32, 0.1, 1.0);
        snprintf(n, sizeof(n), "%snorm_conv.weight", b);   S_ADD1(n, d, ORE_T_F32, 0.1, 1.0);
        S_LIN(b, "conv.pointwise1", d, 2 * d, c->type, 1);
        snprintf(n, sizeof(n), "%sconv.depthwise.weight", b); tl_add(&tl, n, 3, c->taps, 1, d, 1, ORE_T_F32, 0.3, 0.0, 0);
        snprintf(n, sizeof(n), "%sconv.depthwise.bias", b);   S_ADD1(n, d, ORE_T_F32, 0.05, 0.0);
        snprintf(n, sizeof(n), "%sconv.bn.weight", b);        S_ADD1(n, d, ORE_T_F32, 0.1, 1.0);
        snprintf(n, sizeof(n), "%sconv.bn.bias", b);          S_ADD1(n, d, ORE_T_F32, 0.05, 0.0);
        snprintf(n, sizeof(n), "%sconv.bn.running_mean", b);  S_ADD1(n, d, ORE_T_F32, 0.05, 0.0);
        snprintf(n, sizeof(n), "%sconv.bn.running_var", b);   S_ADD1(n, d, ORE_T_F32, 0.02, 0.5);
        S_LIN(b, "conv.pointwise2", d, d, c->type, 1);
    }
    S_ADD1("enc.final_norm.weight", c->width, ORE_T_F32, 0.1, 1.0);
    S_LIN("enc_dec_proj", "", c->width, c->w_width, c->type, 0);
    S_ADD2("dec.embed.token.weight", c->w_width, c->words, ORE_T_Q6_K, 0.02, 0.0);

    for (int i = 0; i < c->writers; ++i) {
        const int d = c->w_width, a = c->w_heads * c->w_head, kv = c->w_kv * c->w_head;
        char b[48];
        snprintf(b, sizeof(b), "dec.blocks.%d.", i);
        snprintf(n, sizeof(n), "%snorm_self.weight", b);        S_ADD1(n, d, ORE_T_F32, 0.1, 1.0);
        S_LIN(b, "self_attn.q", d, a, c->type, 0);
        S_LIN(b, "self_attn.k", d, kv, c->type, 0);
        S_LIN(b, "self_attn.v", d, kv, c->type, 0);
        S_LIN(b, "self_attn.out", a, d, half, 0);
        snprintf(n, sizeof(n), "%sself_attn.q_norm.weight", b); S_ADD1(n, c->w_head, ORE_T_F32, 0.1, 1.0);
        snprintf(n, sizeof(n), "%sself_attn.k_norm.weight", b); S_ADD1(n, c->w_head, ORE_T_F32, 0.1, 1.0);
        snprintf(n, sizeof(n), "%snorm_cross.weight", b);       S_ADD1(n, d, ORE_T_F32, 0.1, 1.0);
        S_LIN(b, "cross_attn.q", d, a, c->type, 0);
        S_LIN(b, "cross_attn.k", d, a, c->type, 0);
        S_LIN(b, "cross_attn.v", d, a, c->type, 0);
        S_LIN(b, "cross_attn.out", a, d, half, 0);
        snprintf(n, sizeof(n), "%scross_attn.q_norm.weight", b); S_ADD1(n, c->w_head, ORE_T_F32, 0.1, 1.0);
        snprintf(n, sizeof(n), "%scross_attn.k_norm.weight", b); S_ADD1(n, c->w_head, ORE_T_F32, 0.1, 1.0);
        snprintf(n, sizeof(n), "%snorm_ff.weight", b);           S_ADD1(n, d, ORE_T_F32, 0.1, 1.0);
        S_LIN(b, "ffn.gate_proj", d, c->w_wide, c->type, 0);
        S_LIN(b, "ffn.up_proj", d, c->w_wide, c->type, 0);
        S_LIN(b, "ffn.down_proj", c->w_wide, d, c->type, 0);
    }
    S_ADD1("dec.final_norm.weight", c->w_width, ORE_T_F32, 0.1, 1.0);

    bytebuf  kv  = { 0 };
    uint64_t nkv = 0;
    kv_str(&kv, &nkv, "general.architecture", "cohere_v2");
    kv_u32(&kv, &nkv, "general.alignment", 32);
    kv_u32(&kv, &nkv, "stt.frontend.num_mels", 128);
    kv_u32(&kv, &nkv, "stt.frontend.sample_rate", 16000);
    kv_u32(&kv, &nkv, "stt.frontend.n_fft", 512);
    kv_u32(&kv, &nkv, "stt.frontend.win_length", 400);
    kv_u32(&kv, &nkv, "stt.frontend.hop_length", 160);
    kv_f32(&kv, &nkv, "stt.frontend.pre_emphasis", 0.97f);
    kv_f32(&kv, &nkv, "stt.frontend.f_min", 0.0f);
    kv_f32(&kv, &nkv, "stt.frontend.f_max", 8000.0f);
    kv_u32(&kv, &nkv, "stt.cohere_v2.encoder.n_layers", (uint32_t) c->layers);
    kv_u32(&kv, &nkv, "stt.cohere_v2.encoder.d_model", (uint32_t) c->width);
    kv_u32(&kv, &nkv, "stt.cohere_v2.encoder.n_heads", (uint32_t) c->heads);
    kv_u32(&kv, &nkv, "stt.cohere_v2.encoder.head_dim", (uint32_t) c->head);
    kv_str(&kv, &nkv, "stt.cohere_v2.encoder.ffn_act", "swiglu_silu");
    kv_f32(&kv, &nkv, "stt.cohere_v2.encoder.ffn_residual_scale", 0.5f);
    kv_str(&kv, &nkv, "stt.cohere_v2.encoder.norm", "rms_norm");
    kv_f32(&kv, &nkv, "stt.cohere_v2.encoder.rms_norm_eps", 1e-6f);
    kv_f32(&kv, &nkv, "stt.cohere_v2.encoder.rope_theta", 10000.0f);
    kv_str(&kv, &nkv, "stt.cohere_v2.encoder.rope_style", "neox");
    kv_u32(&kv, &nkv, "stt.cohere_v2.encoder.conv_kernel", (uint32_t) c->taps);
    kv_str(&kv, &nkv, "stt.cohere_v2.encoder.conv_act", "silu");
    kv_u32(&kv, &nkv, "stt.cohere_v2.encoder.subsampling_factor", 8);
    kv_u32(&kv, &nkv, "stt.cohere_v2.encoder.subsampling_channels", (uint32_t) c->ch);
    kv_str(&kv, &nkv, "stt.cohere_v2.encoder.subsampling_act", "silu");
    kv_u32(&kv, &nkv, "stt.cohere_v2.decoder.n_layers", (uint32_t) c->writers);
    kv_u32(&kv, &nkv, "stt.cohere_v2.decoder.d_model", (uint32_t) c->w_width);
    kv_u32(&kv, &nkv, "stt.cohere_v2.decoder.n_heads", (uint32_t) c->w_heads);
    kv_u32(&kv, &nkv, "stt.cohere_v2.decoder.n_kv_heads", (uint32_t) c->w_kv);
    kv_u32(&kv, &nkv, "stt.cohere_v2.decoder.cross_n_heads", (uint32_t) c->w_heads);
    kv_u32(&kv, &nkv, "stt.cohere_v2.decoder.head_dim", (uint32_t) c->w_head);
    kv_str(&kv, &nkv, "stt.cohere_v2.decoder.ffn_act", "swiglu_silu");
    kv_f32(&kv, &nkv, "stt.cohere_v2.decoder.rms_norm_eps", 1e-6f);
    kv_f32(&kv, &nkv, "stt.cohere_v2.decoder.rope_theta", 10000.0f);
    kv_str(&kv, &nkv, "stt.cohere_v2.decoder.rope_style", "neox");
    kv_u32(&kv, &nkv, "stt.cohere_v2.generation.max_length", (uint32_t) c->max_length);
    const uint32_t prefix[4] = { 9, 7, 4, 5 }, style[2] = { 6, 8 }, lang_ids[1] = { 10 };
    bb_str(&kv, "stt.cohere_v2.prompt.prefix_token_ids"); bb_u32(&kv, 9); bb_u32(&kv, 5); bb_u64(&kv, 4); bb_put(&kv, prefix, 16); ++nkv;
    bb_str(&kv, "stt.cohere_v2.prompt.transcript_style_token_ids"); bb_u32(&kv, 9); bb_u32(&kv, 5); bb_u64(&kv, 2); bb_put(&kv, style, 8); ++nkv;
    bb_str(&kv, "stt.cohere_v2.prompt.language_token_ids"); bb_u32(&kv, 9); bb_u32(&kv, 5); bb_u64(&kv, 1); bb_put(&kv, lang_ids, 4); ++nkv;
    kv_u32(&kv, &nkv, "stt.cohere_v2.prompt.auto_language_token_id", 2);
    bb_str(&kv, "stt.cohere_v2.prompt.languages"); bb_u32(&kv, 9); bb_u32(&kv, 8); bb_u64(&kv, 1); bb_str(&kv, "en"); ++nkv;
    kv_u32(&kv, &nkv, "tokenizer.ggml.eos_token_id", 3);
    bb_str(&kv, "tokenizer.ggml.tokens"); bb_u32(&kv, 9); bb_u32(&kv, 8); bb_u64(&kv, (uint64_t) c->words);
    for (int i = 0; i < c->words; ++i) {
        char s[16];
        if (i < 12) snprintf(s, sizeof(s), "<|c%d|>", i);
        else snprintf(s, sizeof(s), "%sw%d", (i % 3) ? "" : "\xe2\x96\x81", i);
        bb_str(&kv, s);
    }
    ++nkv;
    bb_str(&kv, "tokenizer.ggml.token_type"); bb_u32(&kv, 9); bb_u32(&kv, 5); bb_u64(&kv, (uint64_t) c->words);
    for (int i = 0; i < c->words; ++i) bb_u32(&kv, i < 12 ? 3 : 1);
    ++nkv;

    const size_t sz = write_gguf_file(path, &kv, nkv, &tl, 32);
    free(kv.p);
    free(tl.t);
    return sz;
#undef S_ADD1
#undef S_ADD2
#undef S_ADD4
#undef S_LIN
}

// ---- synthetic Voice 5.1 (Parakeet TDT 0.6B v3) ----------------------------

static size_t build_voice_gguf(const char * path, int layers, uint32_t wtype) {
    enum { D = 1024, NH = 8, DFF = 4096, KK = 9, NMEL = 128, SC = 256, PH = 640, JH = 640, PV = 8193, ND = 5 };
    const uint32_t pw_type = ORE_T_Q8_0;
    const uint32_t ao_type = ORE_T_Q8_0;
    tlist tl = { 0 };
    char  n[96];
#define V_ADD1(nm, a, ty, sp, lv, spc) tl_add(&tl, nm, 1, a, 1, 1, 1, ty, sp, lv, spc)
#define V_ADD2(nm, a, b, ty, sp, lv)   tl_add(&tl, nm, 2, a, b, 1, 1, ty, sp, lv, 0)
#define V_ADD3(nm, a, b, cc, ty, sp)   tl_add(&tl, nm, 3, a, b, cc, 1, ty, sp, 0.0, 0)
#define V_ADD4(nm, a, b, cc, e, ty, sp) tl_add(&tl, nm, 4, a, b, cc, e, ty, sp, 0.0, 0)

    V_ADD4("enc.pre_encode.conv.0.weight", 3, 3, 1, SC, ORE_T_F32, 0.2);
    V_ADD1("enc.pre_encode.conv.0.bias", SC, ORE_T_F32, 0.05, 0.0, 0);
    V_ADD4("enc.pre_encode.conv.2.weight", 3, 3, 1, SC, ORE_T_F32, 0.2);
    V_ADD1("enc.pre_encode.conv.2.bias", SC, ORE_T_F32, 0.05, 0.0, 0);
    V_ADD4("enc.pre_encode.conv.3.weight", 1, 1, SC, SC, ORE_T_F32, 0.2);
    V_ADD1("enc.pre_encode.conv.3.bias", SC, ORE_T_F32, 0.05, 0.0, 0);
    V_ADD4("enc.pre_encode.conv.5.weight", 3, 3, 1, SC, ORE_T_F32, 0.2);
    V_ADD1("enc.pre_encode.conv.5.bias", SC, ORE_T_F32, 0.05, 0.0, 0);
    V_ADD4("enc.pre_encode.conv.6.weight", 1, 1, SC, SC, ORE_T_F32, 0.2);
    V_ADD1("enc.pre_encode.conv.6.bias", SC, ORE_T_F32, 0.05, 0.0, 0);
    V_ADD2("enc.pre_encode.out.weight", SC * (NMEL / 8), D, ORE_T_F16, 0.1, 0.0);
    V_ADD1("enc.pre_encode.out.bias", D, ORE_T_F32, 0.05, 0.0, 0);

    for (int l = 0; l < layers; ++l) {
#define BN(s) (snprintf(n, sizeof(n), "enc.blocks.%d." s, l), n)
        V_ADD1(BN("norm_ff1.weight"), D, ORE_T_F32, 0.1, 1.0, 0);
        V_ADD1(BN("norm_ff1.bias"), D, ORE_T_F32, 0.05, 0.0, 0);
        V_ADD2(BN("ff1.linear1.weight"), D, DFF, wtype, 0.03, 0.0);
        V_ADD2(BN("ff1.linear2.weight"), DFF, D, wtype, 0.015, 0.0);
        V_ADD1(BN("norm_attn.weight"), D, ORE_T_F32, 0.1, 1.0, 0);
        V_ADD1(BN("norm_attn.bias"), D, ORE_T_F32, 0.05, 0.0, 0);
        V_ADD2(BN("attn.linear_q.weight"), D, D, wtype, 0.03, 0.0);
        V_ADD2(BN("attn.linear_k.weight"), D, D, wtype, 0.03, 0.0);
        V_ADD2(BN("attn.linear_v.weight"), D, D, wtype, 0.03, 0.0);
        V_ADD2(BN("attn.linear_out.weight"), D, D, ao_type, 0.03, 0.0);
        V_ADD2(BN("attn.linear_pos.weight"), D, D, wtype, 0.03, 0.0);
        V_ADD2(BN("attn.pos_bias_u"), D / NH, NH, ORE_T_F32, 0.05, 0.0);
        V_ADD2(BN("attn.pos_bias_v"), D / NH, NH, ORE_T_F32, 0.05, 0.0);
        V_ADD1(BN("norm_conv.weight"), D, ORE_T_F32, 0.1, 1.0, 0);
        V_ADD1(BN("norm_conv.bias"), D, ORE_T_F32, 0.05, 0.0, 0);
        V_ADD3(BN("conv.pointwise1.weight"), 1, D, 2 * D, pw_type, 0.03);
        V_ADD3(BN("conv.pointwise2.weight"), 1, D, D, pw_type, 0.03);
        V_ADD3(BN("conv.depthwise.weight"), KK, 1, D, ORE_T_F32, 0.2);
        V_ADD1(BN("conv.bn.weight"), D, ORE_T_F32, 0.1, 1.0, 0);
        V_ADD1(BN("conv.bn.bias"), D, ORE_T_F32, 0.05, 0.0, 0);
        V_ADD1(BN("conv.bn.running_mean"), D, ORE_T_F32, 0.05, 0.0, 0);
        V_ADD1(BN("conv.bn.running_var"), D, ORE_T_F32, 0.02, 0.5, 0);
        V_ADD1(BN("norm_ff2.weight"), D, ORE_T_F32, 0.1, 1.0, 0);
        V_ADD1(BN("norm_ff2.bias"), D, ORE_T_F32, 0.05, 0.0, 0);
        V_ADD2(BN("ff2.linear1.weight"), D, DFF, wtype, 0.03, 0.0);
        V_ADD2(BN("ff2.linear2.weight"), DFF, D, wtype, 0.015, 0.0);
        V_ADD1(BN("norm_out.weight"), D, ORE_T_F32, 0.1, 1.0, 0);
        V_ADD1(BN("norm_out.bias"), D, ORE_T_F32, 0.05, 0.0, 0);
#undef BN
    }
    V_ADD2("pred.embed.weight", PH, PV, ORE_T_F32, 0.1, 0.0);
    for (int l = 0; l < 2; ++l) {
        snprintf(n, sizeof(n), "pred.lstm.%d.Wx", l);   V_ADD2(n, PH, 4 * PH, ORE_T_F32, 0.05, 0.0);
        snprintf(n, sizeof(n), "pred.lstm.%d.Wh", l);   V_ADD2(n, PH, 4 * PH, ORE_T_F32, 0.05, 0.0);
        snprintf(n, sizeof(n), "pred.lstm.%d.bias", l); V_ADD1(n, 4 * PH, ORE_T_F32, 0.05, 0.0, 0);
    }
    V_ADD2("joint.enc.weight", D, JH, ORE_T_F32, 0.05, 0.0);
    V_ADD1("joint.enc.bias", JH, ORE_T_F32, 0.05, 0.0, 0);
    V_ADD2("joint.pred.weight", PH, JH, ORE_T_F32, 0.05, 0.0);
    V_ADD1("joint.pred.bias", JH, ORE_T_F32, 0.05, 0.0, 0);
    V_ADD2("joint.out.weight", JH, PV + ND, ORE_T_F32, 0.05, 0.0);
    V_ADD1("joint.out.bias", PV + ND, ORE_T_F32, 0.05, 0.0, 5);

    bytebuf  kv  = { 0 };
    uint64_t nkv = 0;
    kv_str(&kv, &nkv, "general.architecture", "parakeet");
    kv_str(&kv, &nkv, "stt.parakeet.head_kind", "tdt");
    kv_str(&kv, &nkv, "stt.parakeet.encoder.att_context_style", "regular");
    kv_str(&kv, &nkv, "stt.parakeet.encoder.conv_norm_type", "batch_norm");
    kv_str(&kv, &nkv, "stt.parakeet.joint.activation", "relu");
    kv_str(&kv, &nkv, "stt.frontend.type", "mel");
    kv_str(&kv, &nkv, "stt.frontend.window", "hann");
    kv_str(&kv, &nkv, "stt.frontend.normalize", "per_feature");
    kv_u32(&kv, &nkv, "stt.parakeet.encoder.n_layers", (uint32_t) layers);
    kv_u32(&kv, &nkv, "stt.parakeet.encoder.d_model", D);
    kv_u32(&kv, &nkv, "stt.parakeet.encoder.n_heads", NH);
    kv_u32(&kv, &nkv, "stt.parakeet.encoder.d_ff", DFF);
    kv_u32(&kv, &nkv, "stt.parakeet.encoder.conv_kernel", KK);
    kv_u32(&kv, &nkv, "stt.parakeet.encoder.subsampling_factor", 8);
    kv_u32(&kv, &nkv, "stt.parakeet.encoder.subsampling_channels", SC);
    kv_bool(&kv, &nkv, "stt.parakeet.encoder.use_bias", 0);
    kv_bool(&kv, &nkv, "stt.parakeet.encoder.xscaling", 0);
    kv_i32(&kv, &nkv, "stt.parakeet.encoder.att_context_left", -1);
    kv_i32(&kv, &nkv, "stt.parakeet.encoder.att_context_right", -1);
    kv_u32(&kv, &nkv, "stt.parakeet.predictor.hidden", PH);
    kv_u32(&kv, &nkv, "stt.parakeet.predictor.n_layers", 2);
    kv_u32(&kv, &nkv, "stt.parakeet.predictor.vocab", PV);
    kv_u32(&kv, &nkv, "stt.parakeet.joint.hidden", JH);
    kv_u32(&kv, &nkv, "stt.parakeet.joint.num_extra_outputs", ND);
    kv_u32(&kv, &nkv, "tokenizer.ggml.blank_token_id", PV - 1);
    kv_u32(&kv, &nkv, "stt.frontend.num_mels", NMEL);
    kv_u32(&kv, &nkv, "stt.frontend.sample_rate", 16000);
    kv_u32(&kv, &nkv, "stt.frontend.n_fft", 512);
    kv_u32(&kv, &nkv, "stt.frontend.win_length", 400);
    kv_u32(&kv, &nkv, "stt.frontend.hop_length", 160);
    kv_f32(&kv, &nkv, "stt.frontend.f_min", 0.0f);
    kv_f32(&kv, &nkv, "stt.frontend.f_max", 8000.0f);
    kv_f32(&kv, &nkv, "stt.frontend.pre_emphasis", 0.97f);
    kv_f32(&kv, &nkv, "stt.frontend.dither", 0.0f);
    bb_str(&kv, "stt.parakeet.tdt.durations"); bb_u32(&kv, 9); bb_u32(&kv, 4); bb_u64(&kv, ND);
    for (uint32_t i = 0; i < ND; ++i) bb_u32(&kv, i);
    ++nkv;
    bb_str(&kv, "tokenizer.ggml.tokens"); bb_u32(&kv, 9); bb_u32(&kv, 8); bb_u64(&kv, PV);
    for (int i = 0; i < PV; ++i) {
        char s[16];
        if (i == PV - 1) strcpy(s, "<blk>");
        else snprintf(s, sizeof(s), "\xe2\x96\x81t%d", i);
        bb_str(&kv, s);
    }
    ++nkv;

    const size_t sz = write_gguf_file(path, &kv, nkv, &tl, 32);
    free(kv.p);
    free(tl.t);
    return sz;
#undef V_ADD1
#undef V_ADD2
#undef V_ADD3
#undef V_ADD4
}

// ---- benchmark runners -----------------------------------------------------

static void bench_ear(const char * scratch, const char * label, uint32_t wtype, int full_flag,
                      const int * threads_list, int n_threads, int seconds, int reps, const char * kname) {
    ear_cfg c = { 0 };
    c.width = 512; c.head = 64; c.hidden = 512; c.pieces = 2048; c.per_frame = 3;
    c.c1 = 16; c.c2 = 64; c.c3 = 128; c.mid = 384;
    c.stacks = 3;
    c.d[0] = 512;  c.d[1] = 1024; c.d[2] = 512;
    c.up[0] = 2048; c.up[1] = 3072; c.up[2] = 2048;
    c.pair[0] = 1; c.pair[1] = 2; c.pair[2] = 1;
    c.taps[0] = 15; c.taps[1] = 7; c.taps[2] = 15;
    c.full_layers[0] = 6; c.full_layers[1] = 12; c.full_layers[2] = 6;  // 24L (~355M params)
    const int scale = full_flag ? 1 : 2;
    for (int s = 0; s < 3; ++s) c.layers[s] = c.full_layers[s] / scale;
    c.type = wtype;

    char path[512];
    snprintf(path, sizeof(path), "%s/tmp_bench_ear_%s.gguf", scratch, label);
    const size_t fbytes = build_ear_gguf(path, &c);
    const char * err = NULL;
    ore_ear_model * m = ore_ear_model_open(path, &err);
    if (!m) { fprintf(stderr, "ear open failed: %s\n", err ? err : "?"); remove(path); exit(1); }
    ore_ear_model_read_ahead(m);

    const int n_samples = seconds * 16000;
    float * clip = make_clip(n_samples);

    // Calibrate blank bias once from the 86th-percentile logit margin over the
    // encoder frames so synthetic Ear emits realistic ~3.5 pieces/s (instead of
    // all-blank or max-3-per-frame saturation).
    const int V = m->n_pieces + 1;
    const float * orig_out_b = m->out_b;
    float * cal_out_b = (float *) malloc((size_t) V * sizeof(float));
    if (!cal_out_b) exit(1);
    memcpy(cal_out_b, orig_out_b, (size_t) V * sizeof(float));
    {
        ore_ear * e0 = ore_ear_open_kernels(m, 1, kname);
        if (!e0) exit(1);
        ore_ear_set_gpu_enabled(e0, 0);
        cal_out_b[m->n_pieces] = 1e6f;  // fast blank-only encoder warmup
        m->out_b = cal_out_b;
        if (ore_ear_run(e0, clip, n_samples) != ORE_OK) exit(1);
        const int T = e0->frames, n = m->hidden;
        double * margins = (double *) malloc((size_t) T * sizeof(double));
        float * a = (float *) malloc((size_t) n * sizeof(float));
        float * sc = (float *) malloc((size_t) V * sizeof(float));
        const ore_kernels * kk = kname ? ore_kernels_named(kname) : ore_kernels_pick();
        for (int t = 0; t < T; ++t) {
            const float * x = e0->proj + (size_t) t * n;
            for (int i = 0; i < n; ++i) {
                const float v = x[i] + m->pred_b[i];
                a[i]          = v > 0.0f ? v : 0.0f;
            }
            kk->gemv_f32(m->out_w, V, n, a, sc);
            float top = -1e30f;
            for (int v = 0; v < m->n_pieces; ++v) {
                float lv = sc[v] + orig_out_b[v];
                if (lv > top) top = lv;
            }
            margins[t] = (double) (top - sc[m->n_pieces]);
        }
        qsort(margins, (size_t) T, sizeof(double), cmp_double);
        int target = (int) (3.5 * seconds);
        if (target < 1) target = 1;
        if (target >= T) target = T - 1;
        cal_out_b[m->n_pieces] = (float) margins[T - target];
        free(margins); free(a); free(sc);
        ore_ear_close(e0);
    }

    printf("\n=== EAR (%s, %d/%d layers [scale=%dx], d={512,1024,512}, vocab=%d, file=%.1f MB, clip=%ds) ===\n",
           label, m->n_layers, 24, scale, c.pieces, (double) fbytes / 1e6, seconds);
    printf("threads | feat_med(min) | enc_raw_med(min) | enc_full_med(min) | dec_med(min) | full_tot_med(min) | ms/s_med(min) | cpu_ms_med | priv_MB | HWM_MB\n");

    for (int ti = 0; ti < n_threads; ++ti) {
        const int th = threads_list[ti];
        ore_ear * e = ore_ear_open_kernels(m, th, kname);
        if (!e) { fprintf(stderr, "ear session failed\n"); exit(1); }
        ore_ear_set_gpu_enabled(e, 0);
        // warmup
        if (ore_ear_run(e, clip, n_samples) != ORE_OK) { fprintf(stderr, "ear warmup failed\n"); exit(1); }

        double feat[64], enc[64], enc_full[64], dec[64], tot_full[64], cpu_t[64];
        int pieces_emitted = 0;
        for (int r = 0; r < reps; ++r) {
            const double c0 = cpu_now_ms();
            const ore_status st = ore_ear_run(e, clip, n_samples);
            const double c1 = cpu_now_ms();
            if (st != ORE_OK) { fprintf(stderr, "ear run failed\n"); exit(1); }
            ore_ear_timings tm;
            ore_ear_last_timings(e, &tm);
            feat[r]     = tm.sound_ms;
            enc[r]      = tm.encoder_ms;
            enc_full[r] = tm.encoder_ms * (double) scale;
            dec[r]      = tm.words_ms;
            tot_full[r] = feat[r] + enc_full[r] + dec[r];
            cpu_t[r]    = (c1 - c0) + (double) (scale - 1) * (c1 - c0) * (tm.encoder_ms / (tm.sound_ms + tm.encoder_ms + tm.words_ms + 1e-9));
            if (r == 0) {
                const char * txt = ore_ear_text(e);
                pieces_emitted = 0;
                for (const char * p = txt; *p; ++p) if (*p == 'p') ++pieces_emitted;
            }
        }
        (void) pieces_emitted;
        const double f_med = median_of(feat, reps), f_min = min_of(feat, reps);
        const double e_med = median_of(enc, reps),  e_min = min_of(enc, reps);
        const double ef_med = median_of(enc_full, reps), ef_min = min_of(enc_full, reps);
        const double d_med = median_of(dec, reps),  d_min = min_of(dec, reps);
        const double t_med = median_of(tot_full, reps), t_min = min_of(tot_full, reps);
        const double c_med = median_of(cpu_t, reps);
        printf("%7d | %6.1f(%5.1f) | %8.1f(%7.1f) | %9.1f(%7.1f) | %6.1f(%5.1f) | %9.1f(%7.1f) | %6.1f(%5.1f) | %10.1f | %7.1f | %6.1f  [pieces~%d]\n",
               th, f_med, f_min, e_med, e_min, ef_med, ef_min, d_med, d_min, t_med, t_min,
               t_med / seconds, t_min / seconds, c_med, proc_private_mb(), proc_status_mb("VmHWM:"), pieces_emitted);
        ore_ear_close(e);
    }

    free(clip);
    m->out_b = orig_out_b;
    free(cal_out_b);
    ore_ear_model_close(m);
    remove(path);
}

static void bench_scribe(const char * scratch, const int * threads_list, int n_threads, int seconds, int reps,
                         const char * kname) {
    scribe_cfg c = { 0 };
    c.ch = 256; c.width = 1024; c.heads = 8; c.head = 128; c.wide = 4096; c.taps = 9;
    c.layers = 8; c.full_layers = 48;  // 1/6 of 48L (~113 MB enc > 7x L3)
    c.w_width = 1024; c.w_heads = 8; c.w_kv = 4; c.w_head = 128; c.w_wide = 4096;
    c.writers = 8; c.full_writers = 8;  // ALL 8 decoder layers
    c.words = 16384;
    const int target_pieces = 3 * seconds;  // 3.0 pieces/s = 30 pieces for 10s
    c.max_length = ORE_MAX(16, 6 + target_pieces);
    c.type = ORE_T_Q3_K;

    char path[512];
    snprintf(path, sizeof(path), "%s/tmp_bench_scribe.gguf", scratch);
    const size_t fbytes = build_scribe_gguf(path, &c);
    const char * err = NULL;
    ore_scribe_model * m = ore_scribe_model_open(path, &err);
    if (!m) { fprintf(stderr, "scribe open failed: %s\n", err ? err : "?"); remove(path); exit(1); }
    ore_scribe_model_read_ahead(m);

    const int n_samples = seconds * 16000;
    float * clip = make_clip(n_samples);
    const int enc_scale = c.full_layers / c.layers;

    printf("\n=== SCRIBE (Q3_K/Q4_K/Q6_K, %d/%d enc layers [scale=%dx], %d/%d dec layers, vocab=%d, %d pieces, file=%.1f MB, clip=%ds) ===\n",
           c.layers, c.full_layers, enc_scale, c.writers, c.full_writers, c.words, target_pieces, (double) fbytes / 1e6, seconds);
    printf("threads | feat_med(min) | enc8_med(min) | enc48_med(min) | dec30_1t_med(min) | dec30_spec_med(min) | tot48_spec_med(min) | ms/s_spec | cpu_enc48 | cpu_dec_spec | priv_MB | HWM_MB\n");

    for (int ti = 0; ti < n_threads; ++ti) {
        const int th = threads_list[ti];
        ore_scribe * s = ore_scribe_open_kernels(m, th, kname);
        if (!s) { fprintf(stderr, "scribe session failed\n"); exit(1); }
        ore_scribe_set_gpu_enabled(s, 0);
        // Warmup (no guess) to capture generated pieces for 100% hit speculative decoding
        if (ore_scribe_run(s, clip, n_samples, "en") != ORE_OK) { fprintf(stderr, "scribe warmup failed\n"); exit(1); }
        int saved_guess[SCRIBE_MAX_PIECES];
        const int from = m->n_prompt + 1;
        const int n_gen = s->timings.pieces;
        for (int i = 0; i < n_gen; ++i) saved_guess[i] = s->pieces[from + i];

        double feat[64], enc8[64], enc48[64], dec1[64], dec_spec[64], tot_spec[64], cpu_e48[64], cpu_ds[64];
        int rounds_1 = 0, rounds_spec = 0;
        for (int r = 0; r < reps; ++r) {
            // Pass A: no guess (1 token per round)
            const double c0 = cpu_now_ms();
            if (ore_scribe_run(s, clip, n_samples, "en") != ORE_OK) exit(1);
            const double c1 = cpu_now_ms();
            ore_scribe_timings t1;
            ore_scribe_last_timings(s, &t1);
            rounds_1 = t1.rounds;

            // Pass B: speculative 100% hit (up to 16 tokens per round)
            memcpy(s->guess, saved_guess, (size_t) n_gen * sizeof(int));
            s->n_guess = n_gen;
            const double c2 = cpu_now_ms();
            if (ore_scribe_run(s, clip, n_samples, "en") != ORE_OK) exit(1);
            const double c3 = cpu_now_ms();
            ore_scribe_timings t2;
            ore_scribe_last_timings(s, &t2);
            rounds_spec = t2.rounds;

            feat[r]     = 0.5 * (t1.sound_ms + t2.sound_ms);
            enc8[r]     = 0.5 * (t1.encoder_ms + t2.encoder_ms);
            enc48[r]    = enc8[r] * (double) enc_scale;
            dec1[r]     = t1.words_ms;
            dec_spec[r] = t2.words_ms;
            tot_spec[r] = feat[r] + enc48[r] + dec_spec[r];
            const double wall2 = t2.sound_ms + t2.encoder_ms + t2.words_ms + 1e-9;
            cpu_e48[r]  = (c3 - c2) * (t2.encoder_ms / wall2) * (double) enc_scale;
            cpu_ds[r]   = (c3 - c2) * (t2.words_ms / wall2);
            (void) c0; (void) c1;
        }
        const double f_med = median_of(feat, reps), f_min = min_of(feat, reps);
        const double e8_med = median_of(enc8, reps), e8_min = min_of(enc8, reps);
        const double e48_med = median_of(enc48, reps), e48_min = min_of(enc48, reps);
        const double d1_med = median_of(dec1, reps), d1_min = min_of(dec1, reps);
        const double ds_med = median_of(dec_spec, reps), ds_min = min_of(dec_spec, reps);
        const double ts_med = median_of(tot_spec, reps), ts_min = min_of(tot_spec, reps);
        printf("%7d | %6.1f(%5.1f) | %6.1f(%5.1f) | %7.1f(%6.1f) | %9.1f(%7.1f) | %10.1f(%8.1f) | %10.1f(%8.1f) | %9.1f | %9.1f | %12.1f | %7.1f | %6.1f  [rounds: %d vs %d]\n",
               th, f_med, f_min, e8_med, e8_min, e48_med, e48_min, d1_med, d1_min, ds_med, ds_min,
               ts_med, ts_min, ts_med / seconds, median_of(cpu_e48, reps), median_of(cpu_ds, reps),
               proc_private_mb(), proc_status_mb("VmHWM:"), rounds_1, rounds_spec);
        ore_scribe_close(s);
    }

    free(clip);
    ore_scribe_model_close(m);
    remove(path);
}

static void bench_voice(const char * scratch, const char * label, uint32_t wtype, int bench_layers,
                        const int * threads_list, int n_threads, int seconds, int reps, const char * kname) {
    char path[512];
    snprintf(path, sizeof(path), "%s/tmp_bench_voice_%s.gguf", scratch, label);
    const size_t fbytes = build_voice_gguf(path, bench_layers, wtype);
    const char * err = NULL;
    ore_model * m = ore_model_open(path, &err);
    if (!m) { fprintf(stderr, "voice open failed: %s\n", err ? err : "?"); remove(path); exit(1); }
    ore_model_read_ahead(m);

    const int n_samples = seconds * 16000;
    float * clip = make_clip(n_samples);
    const int scale = 24 / bench_layers;

    printf("\n=== VOICE 5.1 (%s, %d/24 layers [scale=%dx], d=1024, d_ff=4096, vocab=8192, file=%.1f MB, clip=%ds) ===\n",
           label, bench_layers, scale, (double) fbytes / 1e6, seconds);
    printf("threads | mel_med(min) | enc_raw_med(min) | enc24_med(min) | dec_med(min) | tot24_med(min) | ms/s_med | cpu_ms_med | priv_MB | HWM_MB\n");

    for (int ti = 0; ti < n_threads; ++ti) {
        const int th = threads_list[ti];
        ore_session * s = ore_session_open_kernels(m, th, kname);
        if (!s) { fprintf(stderr, "voice session failed\n"); exit(1); }
        ore_session_set_gpu_enabled(s, 0);
        if (ore_run(s, clip, n_samples) != ORE_OK) { fprintf(stderr, "voice warmup failed\n"); exit(1); }

        double mel[64], enc[64], enc24[64], dec[64], tot[64], cpu_t[64];
        for (int r = 0; r < reps; ++r) {
            const double c0 = cpu_now_ms();
            if (ore_run(s, clip, n_samples) != ORE_OK) exit(1);
            const double c1 = cpu_now_ms();
            ore_timings tm;
            ore_last_timings(s, &tm);
            mel[r]   = tm.mel_ms;
            enc[r]   = tm.encode_ms;
            enc24[r] = tm.encode_ms * (double) scale;
            dec[r]   = tm.decode_ms;
            tot[r]   = mel[r] + enc24[r] + dec[r];
            const double wsum = tm.mel_ms + tm.encode_ms + tm.decode_ms + 1e-9;
            cpu_t[r] = (c1 - c0) * ((tm.mel_ms + tm.decode_ms + tm.encode_ms * (double) scale) / wsum);
        }
        printf("%7d | %6.1f(%5.1f) | %8.1f(%7.1f) | %7.1f(%6.1f) | %6.1f(%5.1f) | %7.1f(%6.1f) | %8.1f | %10.1f | %7.1f | %6.1f\n",
               th, median_of(mel, reps), min_of(mel, reps), median_of(enc, reps), min_of(enc, reps),
               median_of(enc24, reps), min_of(enc24, reps), median_of(dec, reps), min_of(dec, reps),
               median_of(tot, reps), min_of(tot, reps), median_of(tot, reps) / seconds,
               median_of(cpu_t, reps), proc_private_mb(), proc_status_mb("VmHWM:"));
        ore_session_close(s);
    }

    free(clip);
    ore_model_close(m);
    remove(path);
}

// ---- fine-grained kernel micro-profile (single thread, exact model shapes) --

static void run_micro_profile(const char * kname) {
    const ore_kernels * k = kname ? ore_kernels_named(kname) : ore_kernels_pick();
    if (!k) { fprintf(stderr, "unknown kernels %s\n", kname); exit(1); }
    printf("\n=== KERNEL MICRO-PROFILE (1 thread, kernels=%s, 10s clip shapes: T=125 @80ms, T=250 @40ms) ===\n", k->name);

    // 1. Scribe Q3_K: 1024 -> 4096 (FFN gate/up) and 4096 -> 1024 (FFN down) at T=125 (encoder) and T=1, T=16 (decoder)
    {
        const int n_in = 1024, n_out = 4096, T = 125;
        const size_t nb3 = (size_t) n_in / 256, nb8 = (size_t) n_in / 32;
        uint8_t * w_q3k = (uint8_t *) ore_alloc((size_t) n_out * nb3 * 110);
        uint8_t * w_q80 = (uint8_t *) ore_alloc((size_t) n_out * nb8 * 34);
        uint8_t * w_q4k = (uint8_t *) ore_alloc((size_t) n_out * nb3 * 144);
        uint8_t * tmp_rows = (uint8_t *) ore_alloc(16 * nb8 * 34);
        float * x = (float *) ore_alloc((size_t) T * n_in * sizeof(float));
        float * y = (float *) ore_alloc((size_t) T * n_out * sizeof(float));
        for (size_t i = 0; i < (size_t) T * n_in; ++i) x[i] = rnd_f();
        for (size_t i = 0; i < (size_t) n_out * nb3 * 110; ++i) w_q3k[i] = (uint8_t) rnd_u32();
        for (size_t i = 0; i < (size_t) n_out * nb8 * 34; ++i) w_q80[i] = (uint8_t) rnd_u32();
        for (size_t i = 0; i < (size_t) n_out * nb3 * 144; ++i) w_q4k[i] = (uint8_t) rnd_u32();
        const uint16_t f16_d = ore_f32_to_f16(0.01f);
        for (int r = 0; r < n_out; ++r) {
            for (size_t b = 0; b < nb3; ++b) {
                memcpy(w_q3k + ((size_t) r * nb3 + b) * 110 + 108, &f16_d, 2);
                memcpy(w_q4k + ((size_t) r * nb3 + b) * 144, &f16_d, 2);
                memcpy(w_q4k + ((size_t) r * nb3 + b) * 144 + 2, &f16_d, 2);
            }
            for (size_t b = 0; b < nb8; ++b) memcpy(w_q80 + ((size_t) r * nb8 + b) * 34, &f16_d, 2);
        }
        ore_qact q80 = { 0 }, q8k = { 0 };
        ore_qact_reserve(&q80, T, n_in, 32);
        ore_qact_reserve(&q8k, T, n_in, 256);

        const int reps = 7;
        double t_q80[16], t_q8k[16], t_unp[16], t_g80[16], t_g4k[16], t_q3_path[16], t_g3k[16];
        double t_gv_q80[16], t_gv_q3_path[16], t_gv_q3k[16], t_gv_q4k[16];
        int8_t xq[1024], xqk[1024]; float xd[32], xdk[4]; int32_t xgs[32];
        ore_quantize_vec_q80(x, n_in, xq, xd);
        ore_quantize_vec_q8k(x, n_in, xqk, xdk, xgs);

        for (int r = 0; r < reps + 1; ++r) {
            double a, b;
            a = now_ms(); k->quantize_q80(x, n_in, 0, q80.ntb, &q80); b = now_ms();
            if (r > 0) t_q80[r - 1] = b - a;
            a = now_ms(); k->quantize_q8k(x, n_in, 0, q8k.ntb, &q8k); b = now_ms();
            if (r > 0) t_q8k[r - 1] = b - a;
            a = now_ms();
            for (int row = 0; row < n_out; row += 16) k->q3k_to_q80(w_q3k + (size_t) row * nb3 * 110, 16 * nb3, tmp_rows);
            b = now_ms();
            if (r > 0) t_unp[r - 1] = b - a;
            a = now_ms(); k->gemm_q80(w_q80, n_in, 0, n_out, &q80, y, n_out); b = now_ms();
            if (r > 0) t_g80[r - 1] = b - a;
            a = now_ms(); k->gemm_q4k(w_q4k, n_in, 0, n_out, &q8k, y, n_out); b = now_ms();
            if (r > 0) t_g4k[r - 1] = b - a;
            a = now_ms();
            for (int row = 0; row < n_out; row += 16) {
                k->q3k_to_q80(w_q3k + (size_t) row * nb3 * 110, 16 * nb3, tmp_rows);
                k->gemm_q80(tmp_rows, n_in, 0, 16, &q80, y + row, n_out);
            }
            b = now_ms();
            if (r > 0) t_q3_path[r - 1] = b - a;
            a = now_ms(); k->gemm_q3k(w_q3k, n_in, 0, n_out, &q8k, y, n_out); b = now_ms();
            if (r > 0) t_g3k[r - 1] = b - a;
            a = now_ms(); k->gemv_q80(w_q80, n_out, n_in, xq, xd, y); b = now_ms();
            if (r > 0) t_gv_q80[r - 1] = b - a;
            a = now_ms();
            for (int row = 0; row < n_out; row += 16) {
                k->q3k_to_q80(w_q3k + (size_t) row * nb3 * 110, 16 * nb3, tmp_rows);
                k->gemv_q80(tmp_rows, 16, n_in, xq, xd, y + row);
            }
            b = now_ms();
            if (r > 0) t_gv_q3_path[r - 1] = b - a;
            a = now_ms(); k->gemv_q3k(w_q3k, n_out, n_in, xqk, xdk, y); b = now_ms();
            if (r > 0) t_gv_q3k[r - 1] = b - a;
            a = now_ms(); k->gemv_q4k(w_q4k, n_out, n_in, xqk, xdk, xgs, y); b = now_ms();
            if (r > 0) t_gv_q4k[r - 1] = b - a;
        }
        const double macs = (double) T * n_in * n_out;
        printf("  1024->4096 T=125 (%.0fM MACs):\n", macs / 1e6);
        printf("    quantize_q80   : med %6.3f ms (min %6.3f ms)\n", median_of(t_q80, reps), min_of(t_q80, reps));
        printf("    quantize_q8k   : med %6.3f ms (min %6.3f ms)\n", median_of(t_q8k, reps), min_of(t_q8k, reps));
        printf("    q3k_to_q80 only: med %6.3f ms (min %6.3f ms)\n", median_of(t_unp, reps), min_of(t_unp, reps));
        printf("    gemm_q80       : med %6.3f ms (min %6.3f ms)  %.1f GMAC/s\n", median_of(t_g80, reps), min_of(t_g80, reps), macs / median_of(t_g80, reps) / 1e6);
        printf("    gemm_q4k       : med %6.3f ms (min %6.3f ms)  %.1f GMAC/s\n", median_of(t_g4k, reps), min_of(t_g4k, reps), macs / median_of(t_g4k, reps) / 1e6);
        printf("    q3k->q80+gemm  : med %6.3f ms (min %6.3f ms)  %.1f GMAC/s\n", median_of(t_q3_path, reps), min_of(t_q3_path, reps), macs / median_of(t_q3_path, reps) / 1e6);
        printf("    gemm_q3k (NEW) : med %6.3f ms (min %6.3f ms)  %.1f GMAC/s\n", median_of(t_g3k, reps), min_of(t_g3k, reps), macs / median_of(t_g3k, reps) / 1e6);
        printf("    gemv_q80 (T=1) : med %6.3f ms (min %6.3f ms)\n", median_of(t_gv_q80, reps), min_of(t_gv_q80, reps));
        printf("    q3k->q80+gemv  : med %6.3f ms (min %6.3f ms)\n", median_of(t_gv_q3_path, reps), min_of(t_gv_q3_path, reps));
        printf("    gemv_q3k (NEW) : med %6.3f ms (min %6.3f ms)\n", median_of(t_gv_q3k, reps), min_of(t_gv_q3k, reps));
        printf("    gemv_q4k (NEW) : med %6.3f ms (min %6.3f ms)\n", median_of(t_gv_q4k, reps), min_of(t_gv_q4k, reps));

        ore_qact_free(&q80); ore_qact_free(&q8k);
        ore_free(w_q3k); ore_free(w_q80); ore_free(w_q4k); ore_free(tmp_rows); ore_free(x); ore_free(y);
    }

    // 2. Attention & DWConv micro-profile: T=125 (d=1024, 8 heads x 128, taps=9) and T=250 (d=512, 8 heads x 64, taps=15)
    {
        const int T = 250, d = 512, heads = 8, hd = 64, taps = 15;
        float * q = (float *) ore_alloc((size_t) T * d * sizeof(float));
        float * kk = (float *) ore_alloc((size_t) T * d * sizeof(float));
        float * v = (float *) ore_alloc((size_t) T * d * sizeof(float));
        float * vt = (float *) ore_alloc((size_t) T * d * sizeof(float));
        float * o = (float *) ore_alloc((size_t) T * d * sizeof(float));
        float * scores = (float *) ore_alloc((size_t) T * T * sizeof(float));
        float * packed = (float *) ore_alloc((size_t) ore_frame_blocks(T) * 16 * T * sizeof(float));
        float * fscr = (float *) ore_alloc((size_t) 6 * T * sizeof(float));
        float * dw = (float *) ore_alloc((size_t) taps * d * sizeof(float));
        float * sc = (float *) ore_alloc((size_t) d * sizeof(float));
        float * bs = (float *) ore_alloc((size_t) d * sizeof(float));
        for (size_t i = 0; i < (size_t) T * d; ++i) { q[i] = rnd_f() * 0.2f; kk[i] = rnd_f() * 0.2f; v[i] = rnd_f() * 0.2f; }
        for (size_t i = 0; i < (size_t) taps * d; ++i) dw[i] = rnd_f() * 0.2f;
        for (int i = 0; i < d; ++i) { sc[i] = 1.0f; bs[i] = 0.1f; }

        const int reps = 7;
        double t_tr[16], t_pk1[16], t_qk[16], t_sm[16], t_pk2[16], t_pv[16], t_att_new[16];
        double t_dw[16], t_dw_rows[16], t_dw_bn[16], t_dw_bn_rows[16], t_sig[16], t_sig_new[16];
        const int blocks = ore_frame_blocks(T);
        for (int r = 0; r < reps + 1; ++r) {
            double a, b;
            a = now_ms();
            for (int i = 0; i < d; ++i) for (int t = 0; t < T; ++t) vt[(size_t) i * T + t] = v[(size_t) t * d + i];
            b = now_ms(); if (r > 0) t_tr[r - 1] = b - a;

            double s_pk1 = 0, s_qk = 0, s_sm = 0, s_pk2 = 0, s_pv = 0;
            for (int h = 0; h < heads; ++h) {
                a = now_ms(); ore_pack16(q + h * hd, d, T, hd, 0, blocks, packed); b = now_ms(); s_pk1 += b - a;
                a = now_ms(); k->gemm_f32(kk + h * hd, 0, d, hd, 0, T, packed, T, scores, T, fscr); b = now_ms(); s_qk += b - a;
                a = now_ms();
                for (int t = 0; t < T; ++t) {
                    float * row = scores + (size_t) t * T;
                    for (int i = 0; i < T; ++i) row[i] *= 0.125f;
                    k->softmax(row, T);
                }
                b = now_ms(); s_sm += b - a;
                a = now_ms(); ore_pack16(scores, T, T, T, 0, blocks, packed); b = now_ms(); s_pk2 += b - a;
                a = now_ms(); k->gemm_f32(vt + (size_t) h * hd * T, 0, T, T, 0, hd, packed, T, o + h * hd, d, fscr); b = now_ms(); s_pv += b - a;
            }
            if (r > 0) { t_pk1[r - 1] = s_pk1; t_qk[r - 1] = s_qk; t_sm[r - 1] = s_sm; t_pk2[r - 1] = s_pk2; t_pv[r - 1] = s_pv; }

            a = now_ms();
            for (int h = 0; h < heads; ++h) {
                k->attend_f32(q + h * hd, d, kk + h * hd, d, v + h * hd, d, o + h * hd, d, T, hd, 0.125f, scores);
            }
            b = now_ms(); if (r > 0) t_att_new[r - 1] = b - a;

            a = now_ms();
            for (int t = 0; t < T; ++t) {
                const float * tp[15];
                for (int j = 0; j < taps; ++j) {
                    int tt = t + j - taps / 2;
                    tp[j] = (tt >= 0 && tt < T) ? q + (size_t) tt * d : NULL;
                }
                k->dwconv_bias(tp, dw, taps, d, bs, o + (size_t) t * d);
            }
            b = now_ms(); if (r > 0) t_dw[r - 1] = b - a;

            a = now_ms(); k->dwconv_bias_rows(q, d, dw, bs, T, 0, T, taps, d, o, d); b = now_ms();
            if (r > 0) t_dw_rows[r - 1] = b - a;

            a = now_ms();
            for (int t = 0; t < T; ++t) {
                const float * tp[15];
                for (int j = 0; j < taps; ++j) {
                    int tt = t + j - taps / 2;
                    tp[j] = (tt >= 0 && tt < T) ? q + (size_t) tt * d : NULL;
                }
                k->dwconv_bn_silu(tp, dw, taps, d, sc, bs, o + (size_t) t * d);
            }
            b = now_ms(); if (r > 0) t_dw_bn[r - 1] = b - a;

            a = now_ms(); k->dwconv_bn_silu_rows(q, d, dw, sc, bs, T, 0, T, taps, d, o, d); b = now_ms();
            if (r > 0) t_dw_bn_rows[r - 1] = b - a;

            a = now_ms();
            for (int i = 0; i < T * d; ++i) o[i] = 1.0f / (1.0f + ore_expf(-q[i]));
            b = now_ms(); if (r > 0) t_sig[r - 1] = b - a;

            memcpy(o, q, (size_t) T * d * sizeof(float));
            a = now_ms(); k->sigmoid(o, (size_t) T * d); b = now_ms();
            if (r > 0) t_sig_new[r - 1] = b - a;
        }
        printf("  Attention+Conv (1 layer, T=250, d=512, 8h x 64, taps=15):\n");
        printf("    old attn total : med %6.3f ms (tr=%.2f pk1=%.2f qk=%.2f sm=%.2f pk2=%.2f pv=%.2f)\n",
               median_of(t_tr, reps) + median_of(t_pk1, reps) + median_of(t_qk, reps) + median_of(t_sm, reps) + median_of(t_pk2, reps) + median_of(t_pv, reps),
               median_of(t_tr, reps), median_of(t_pk1, reps), median_of(t_qk, reps), median_of(t_sm, reps), median_of(t_pk2, reps), median_of(t_pv, reps));
        printf("    attend_f32 NEW : med %6.3f ms (min %6.3f ms)\n", median_of(t_att_new, reps), min_of(t_att_new, reps));
        printf("    dwconv_bias    : med %6.3f ms -> rows NEW: med %6.3f ms (min %6.3f ms)\n",
               median_of(t_dw, reps), median_of(t_dw_rows, reps), min_of(t_dw_rows, reps));
        printf("    dwconv_bn_silu : med %6.3f ms -> rows NEW: med %6.3f ms (min %6.3f ms)\n",
               median_of(t_dw_bn, reps), median_of(t_dw_bn_rows, reps), min_of(t_dw_bn_rows, reps));
        printf("    sigmoid (128k) : scalar %6.3f ms -> AVX2 NEW: med %6.3f ms (min %6.3f ms)\n",
               median_of(t_sig, reps), median_of(t_sig_new, reps), min_of(t_sig_new, reps));

        ore_free(q); ore_free(kk); ore_free(v); ore_free(vt); ore_free(o);
        ore_free(scores); ore_free(packed); ore_free(fscr); ore_free(dw); ore_free(sc); ore_free(bs);
    }
}

// ---- streaming key-up latency benchmark (Task 4) ----------------------------

static void fill_voiced(float * dst, int n, double f0) {
    double a = 0.0;
    for (int i = 0; i < n; ++i) {
        a += 2.0 * M_PI * (f0 + 40.0 * sin(i / 1800.0)) / 16000.0;
        dst[i] = (float) (0.20 * sin(a) + 0.08 * sin(3.0 * a));
    }
}

// 10 s utterance with natural pauses: 3.5 s + 0.35 s pause + 4.15 s + 0.35 s pause + 1.65 s tail = 10.0 s.
static float * make_paused_utterance_10s(int * out_n) {
    const int n = 16000 * 10;
    float *   p = (float *) calloc((size_t) n, sizeof(float));
    if (!p) exit(1);
    fill_voiced(p, (int) (3.5 * 16000), 210.0);
    // [3.50s .. 3.85s): silence
    fill_voiced(p + (int) (3.85 * 16000), (int) (4.15 * 16000), 240.0);
    // [8.00s .. 8.35s): silence
    fill_voiced(p + (int) (8.35 * 16000), (int) (1.65 * 16000), 225.0);
    *out_n = n;
    return p;
}

static void bench_stream(const char * scratch, int reps, const char * kname) {
    int     n_samples = 0;
    float * utt       = make_paused_utterance_10s(&n_samples);
    printf("\n=== STREAMING KEY-UP LATENCY (10 s paused utterance: 3.5s + pause + 4.15s + pause + 1.65s tail; live=2t, keyup=4t) ===\n");
    printf("model             | mode   | segs | tail_s | live_ms_med | keyup_med(min) | keyup_cpu | verdict_300ms\n");

    // 1. Ear Q4_K (full 24/24 layers)
    {
        ear_cfg c = { 0 };
        c.width = 512; c.head = 64; c.hidden = 512; c.pieces = 2048; c.per_frame = 3;
        c.c1 = 16; c.c2 = 64; c.c3 = 128; c.mid = 384; c.stacks = 3;
        c.d[0] = 512; c.d[1] = 1024; c.d[2] = 512; c.up[0] = 2048; c.up[1] = 3072; c.up[2] = 2048;
        c.pair[0] = 1; c.pair[1] = 2; c.pair[2] = 1; c.taps[0] = 15; c.taps[1] = 7; c.taps[2] = 15;
        c.layers[0] = 6; c.layers[1] = 12; c.layers[2] = 6;
        c.type = ORE_T_Q4_K;
        char path[512];
        snprintf(path, sizeof(path), "%s/tmp_bench_stream_ear4.gguf", scratch);
        build_ear_gguf(path, &c);
        ore_ear_model * m = ore_ear_model_open(path, NULL);
        if (!m) { remove(path); exit(1); }
        ore_ear_model_read_ahead(m);
        const int V = m->n_pieces + 1;
        const float * orig_b = m->out_b;
        float * cal_b = (float *) malloc((size_t) V * sizeof(float));
        memcpy(cal_b, orig_b, (size_t) V * sizeof(float));
        cal_b[m->n_pieces] = 1.75f;  // ~3.5 pieces/s
        m->out_b = cal_b;
        ore_ear * e = ore_ear_open_kernels(m, 4, kname);
        ore_ear_set_gpu_enabled(e, 0);
        ore_ear_run(e, utt, n_samples);  // warmup

        double batch_w[32], batch_c[32], str_live[32], str_ku[32], str_kuc[32];
        int segs = 0, tail_n = 0;
        for (int r = 0; r < reps; ++r) {
            ore_ear_set_active_threads(e, 4);
            double t0 = now_ms(), c0 = cpu_now_ms();
            ore_ear_run(e, utt, n_samples);
            batch_c[r] = cpu_now_ms() - c0;
            batch_w[r] = now_ms() - t0;

            ore_second_stream_config cfg;
            ore_second_stream_default_config(&cfg, 0);
            cfg.live_threads = 2; cfg.finish_threads = 4;
            ore_second_stream * ss = ore_second_stream_open_ear(e, &cfg);
            for (int off = 0; off < n_samples; off += 1600) {
                ore_second_stream_push(ss, utt + off, ORE_MIN(1600, n_samples - off), NULL);
            }
            double kc0 = cpu_now_ms();
            ore_second_stream_finish(ss, NULL);
            str_kuc[r] = cpu_now_ms() - kc0;
            ore_second_stream_stats st;
            ore_second_stream_stats_get(ss, &st);
            segs = st.segments_committed; tail_n = st.tail_samples;
            str_live[r] = st.live_compute_ms;
            str_ku[r]   = st.keyup_ms;
            ore_second_stream_close(ss);
        }
        printf("%-17s | %-6s | %4d | %6.2f | %11.1f | %7.1f(%6.1f) | %9.1f | %s\n",
               "Ear Q4_K (24/24L)", "batch", 0, 10.0, 0.0, median_of(batch_w, reps), min_of(batch_w, reps),
               median_of(batch_c, reps), min_of(batch_w, reps) <= 300.0 ? "PASS" : "OVER");
        printf("%-17s | %-6s | %4d | %6.2f | %11.1f | %7.1f(%6.1f) | %9.1f | %s\n",
               "Ear Q4_K (24/24L)", "stream", segs, (double) tail_n / 16000.0, median_of(str_live, reps),
               median_of(str_ku, reps), min_of(str_ku, reps), median_of(str_kuc, reps),
               min_of(str_ku, reps) <= 300.0 ? "PASS" : "OVER");
        ore_ear_close(e);
        m->out_b = orig_b; free(cal_b);
        ore_ear_model_close(m);
        remove(path);
    }

    // 2. Scribe Q3_K (8/48L scaled 6x encoder + full 8/8L decoder, speculative)
    {
        scribe_cfg c = { 0 };
        c.ch = 256; c.width = 1024; c.heads = 8; c.head = 128; c.wide = 4096; c.taps = 9;
        c.layers = 8; c.full_layers = 48;
        c.w_width = 1024; c.w_heads = 8; c.w_kv = 4; c.w_head = 128; c.w_wide = 4096;
        c.writers = 8; c.full_writers = 8; c.words = 16384; c.max_length = 16;  // 6 prompt + up to 10 pieces (1.8s tail)
        c.type = ORE_T_Q3_K;
        char path[512];
        snprintf(path, sizeof(path), "%s/tmp_bench_stream_scribe.gguf", scratch);
        build_scribe_gguf(path, &c);
        ore_scribe_model * m = ore_scribe_model_open(path, NULL);
        if (!m) { remove(path); exit(1); }
        ore_scribe_model_read_ahead(m);
        ore_scribe * s = ore_scribe_open_kernels(m, 4, kname);
        ore_scribe_set_gpu_enabled(s, 0);
        // Warmup on tail to capture exact speculative pieces (100% hit rate like Voice 5.1 handoff)
        const int tail_off = (int) (8.18 * 16000);
        ore_scribe_run(s, utt + tail_off, n_samples - tail_off, "en");
        int saved_g[SCRIBE_MAX_PIECES];
        const int from = m->n_prompt + 1, ng = s->timings.pieces;
        for (int i = 0; i < ng; ++i) saved_g[i] = s->pieces[from + i];

        double batch_w48[32], batch_c48[32], str_live[32], str_ku48[32], str_kuc48[32];
        int segs = 0, tail_n = 0;
        for (int r = 0; r < reps; ++r) {
            // Batch 10s (4t)
            ore_scribe_set_active_threads(s, 4);
            memcpy(s->guess, saved_g, (size_t) ng * sizeof(int));
            s->n_guess = ng;
            double bc0 = cpu_now_ms();
            ore_scribe_run(s, utt, n_samples, "en");
            double bcpu = cpu_now_ms() - bc0;
            ore_scribe_timings bt;
            ore_scribe_last_timings(s, &bt);
            const double bw48 = bt.sound_ms + bt.encoder_ms * 6.0 + bt.words_ms;
            const double braw = bt.sound_ms + bt.encoder_ms + bt.words_ms + 1e-9;
            batch_w48[r] = bw48;
            batch_c48[r] = bcpu * (bw48 / braw);

            // Stream 10s (live=2t, keyup=4t)
            ore_second_stream_config cfg;
            ore_second_stream_default_config(&cfg, 1);
            cfg.live_threads = 2; cfg.finish_threads = 4; cfg.max_segment_ms = 4500;
            ore_second_stream * ss = ore_second_stream_open_scribe(s, "en", &cfg);
            for (int off = 0; off < n_samples; off += 1600) {
                ore_second_stream_push(ss, utt + off, ORE_MIN(1600, n_samples - off), NULL);
            }
            memcpy(s->guess, saved_g, (size_t) ng * sizeof(int));
            s->n_guess = ng;
            double kc0 = cpu_now_ms();
            ore_second_stream_finish(ss, NULL);
            double kcpu = cpu_now_ms() - kc0;
            ore_second_stream_stats st;
            ore_second_stream_stats_get(ss, &st);
            segs = st.segments_committed; tail_n = st.tail_samples;
            const double ku_scaled = st.keyup_sound_ms + st.keyup_encoder_ms * 6.0 + st.keyup_words_ms;
            const double raw_w     = st.keyup_sound_ms + st.keyup_encoder_ms + st.keyup_words_ms + 1e-9;
            str_live[r]  = st.live_compute_ms;
            str_ku48[r]  = ku_scaled;
            str_kuc48[r] = kcpu * (ku_scaled / raw_w);
            ore_second_stream_close(ss);
        }
        printf("%-17s | %-6s | %4d | %6.2f | %11.1f | %7.1f(%6.1f) | %9.1f | %s\n",
               "Scribe Q3_K (48L)", "batch", 0, 10.0, 0.0, median_of(batch_w48, reps), min_of(batch_w48, reps),
               median_of(batch_c48, reps), min_of(batch_w48, reps) <= 300.0 ? "PASS" : "OVER");
        printf("%-17s | %-6s | %4d | %6.2f | %11.1f | %7.1f(%6.1f) | %9.1f | %s\n",
               "Scribe Q3_K (48L)", "stream", segs, (double) tail_n / 16000.0, median_of(str_live, reps),
               median_of(str_ku48, reps), min_of(str_ku48, reps), median_of(str_kuc48, reps),
               min_of(str_ku48, reps) <= 300.0 ? "PASS" : "OVER");
        ore_scribe_close(s);
        ore_scribe_model_close(m);
        remove(path);
    }
    free(utt);
}

static int parse_ints(const char * s, int * out, int max) {
    int n = 0;
    while (*s && n < max) {
        char * end = NULL;
        out[n] = (int) strtol(s, &end, 10);
        if (end == s || out[n] <= 0) break;
        ++n;
        s = *end == ',' ? end + 1 : end;
    }
    return n;
}

int main(int argc, char ** argv) {
    const char * model   = "all";
    const char * scratch = "build";
    const char * kname   = NULL;
    int          threads[8] = { 1, 2, 4 }, n_threads = 3;
    int          seconds = 10, reps = 5, profile = 0;

    for (int i = 1; i < argc; ++i) {
        if (!strcmp(argv[i], "--model") && i + 1 < argc)        model = argv[++i];
        else if (!strcmp(argv[i], "--threads") && i + 1 < argc) n_threads = parse_ints(argv[++i], threads, 8);
        else if (!strcmp(argv[i], "--seconds") && i + 1 < argc) seconds = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--reps") && i + 1 < argc)    reps = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--scratch") && i + 1 < argc) scratch = argv[++i];
        else if (!strcmp(argv[i], "--kernels") && i + 1 < argc) kname = argv[++i];
        else if (!strcmp(argv[i], "--profile"))                 profile = 1;
        else {
            fprintf(stderr, "usage: second-bench [--model all|ear|ear4|scribe|voice|voice4|stream|none] [--threads 1,2,4] [--seconds 10] [--reps 5] [--kernels NAME] [--scratch DIR] [--profile]\n");
            return 2;
        }
    }
    if (reps < 1) reps = 1;
    if (reps > 64) reps = 64;

    print_loadavg();
    if (profile) run_micro_profile(kname);

    if (!strcmp(model, "all") || !strcmp(model, "ear")) {
        bench_ear(scratch, "Q8_0", ORE_T_Q8_0, 0, threads, n_threads, seconds, reps, kname);
    }
    if (!strcmp(model, "all") || !strcmp(model, "ear4")) {
        bench_ear(scratch, "Q4_K", ORE_T_Q4_K, 1, threads, n_threads, seconds, reps, kname);
    }
    if (!strcmp(model, "all") || !strcmp(model, "scribe")) {
        bench_scribe(scratch, threads, n_threads, seconds, reps, kname);
    }
    if (!strcmp(model, "all") || !strcmp(model, "voice")) {
        bench_voice(scratch, "Q8_0", ORE_T_Q8_0, 6, threads, n_threads, seconds, reps, kname);
    }
    if (!strcmp(model, "all") || !strcmp(model, "voice4")) {
        bench_voice(scratch, "Q4_K_M", ORE_T_Q4_K, 8, threads, n_threads, seconds, reps, kname);
    }
    if (!strcmp(model, "stream")) {
        bench_stream(scratch, reps, kname);
    }
    return 0;
}
