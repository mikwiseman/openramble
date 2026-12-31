// test_ear - checks the second network without its model file.
//
//   test_ear [SCRATCH_FILE]
//
// A small network of the same kind with made-up weights is written to a file
// and read back. What the engine computes must be what the plain definition,
// written out below in double precision, gives; every kernel table must give
// the same bits; the graphics processor must come close. Then everything that
// can go wrong goes wrong: files cut short and damaged at every place, each
// allocation refused in turn, and a reading stopped at every point where it
// asks. None may crash, and the reading after must be as good as the first.
#include "../src/ore_base.h"
#include "../src/ore_kernels.h"

#include <stdio.h>
#include <stdlib.h>

// The source is compiled into this program with allocations that can be
// refused; the library's own copy is then never linked.
static long refuse_at = -1, asked, real_allocs;
static int refused(void) { return asked++ == refuse_at; }
static void * test_alloc(size_t n) {
    if (refused()) return NULL;
    ++real_allocs;
    return ore_alloc(n);
}
static void * test_calloc(size_t a, size_t b) {
    if (refused()) return NULL;
    ++real_allocs;
    return calloc(a, b);
}
static void * test_realloc(void * p, size_t n) {
    if (refused()) return NULL;
    ++real_allocs;
    return realloc(p, n);
}
static int test_reserve(ore_qact * a, int rows, int n, int block) {
    if (refused()) return 0;
    const size_t prev_cap = a ? a->cap : 0;
    const int    ok       = ore_qact_reserve(a, rows, n, block);
    if (ok && a && a->cap != prev_cap) ++real_allocs;
    return ok;
}
#define ore_alloc test_alloc
#define ore_qact_reserve test_reserve
#define calloc test_calloc
#define realloc test_realloc
#include "../src/ore_ear.c"
#include "../src/ore_ear_lock.c"
#include "../src/ore_ear_vocab.c"
#include "mapped_pages.h"
#undef ore_alloc
#undef ore_qact_reserve
#undef calloc
#undef realloc

static int failures = 0;
#define CHECK(cond, ...)                    \
    do {                                    \
        if (!(cond)) {                      \
            printf("FAILED: " __VA_ARGS__); \
            printf("\n");                   \
            ++failures;                     \
        }                                   \
    } while (0)

static uint32_t rng = 0x2545f491u;
static uint32_t rnd_u32(void) {
    rng = rng * 1664525u + 1013904223u;
    return rng >> 8;
}
static float rnd_f(void) {  // about normal, 1 wide
    float s = 0;
    for (int i = 0; i < 4; ++i) s += (float) rnd_u32() * (1.0f / 16777216.0f);
    return (s - 2.0f) * 1.7f;
}

// ---- a small network ----------------------------------------------------------------

typedef struct {
    char      name[48];
    int       n_in, n_out;
    uint32_t  type;
    double *  v;      // the values the engine must see
    uint8_t * raw;
    size_t    bytes;
} tensor;

typedef struct {
    tensor t[256];
    int    n;
    int    width, hidden, pieces, languages;
    int    c1, c2, c3, mid;       // the front end's channels
    int    head, per_frame, att;  // att: how much of a layer's width attention has, in halves
    int    stacks, d[4], layers[4], pair[4], taps[4], up[4];
} network;

static tensor * find(const network * w, const char * name) {
    for (int i = 0; i < w->n; ++i) {
        if (strcmp(w->t[i].name, name) == 0) return (tensor *) &w->t[i];
    }
    return NULL;
}

static const double * V(const network * w, const char * fmt, int a) {
    char name[32];
    snprintf(name, sizeof(name), fmt, a);
    const tensor * t = find(w, name);
    if (!t) {
        printf("the test has no tensor %s\n", name);
        exit(2);
    }
    return t->v;
}

static tensor * add(network * w, const char * name, int n_in, int n_out, uint32_t type, double spread, double level) {
    tensor * t = &w->t[w->n++];
    snprintf(t->name, sizeof(t->name), "%s", name);
    t->n_in  = n_in;
    t->n_out = n_out;
    if (type == ORE_T_Q4_K && n_in % 256) type = ORE_T_Q8_0;
    t->type        = type;
    const size_t n = (size_t) n_in * (size_t) n_out;
    t->v           = (double *) malloc(n * sizeof(double));
    t->bytes       = type == ORE_T_F32 ? n * 4 : type == ORE_T_F16 ? n * 2 : type == ORE_T_Q8_0 ? n / 32 * 34 : n / 256 * 144;
    t->raw         = (uint8_t *) malloc(t->bytes);
    if (type == ORE_T_F32) {
        for (size_t i = 0; i < n; ++i) {
            const float f = (float) (level + spread * rnd_f());
            memcpy(t->raw + 4 * i, &f, 4);
            t->v[i] = f;
        }
    } else if (type == ORE_T_F16) {
        for (size_t i = 0; i < n; ++i) {
            const uint16_t h = ore_f32_to_f16((float) (level + spread * rnd_f()));
            memcpy(t->raw + 2 * i, &h, 2);
            t->v[i] = ore_f16_to_f32(h);
        }
    } else if (type == ORE_T_Q8_0) {
        for (size_t b = 0; b < n / 32; ++b) {
            uint8_t *      p = t->raw + b * 34;
            const uint16_t h = ore_f32_to_f16((float) (spread * 3.0 / 127.0));
            memcpy(p, &h, 2);
            for (int i = 0; i < 32; ++i) {
                const float x   = rnd_f() * 42.0f;  // drawn once: ORE_MAX reads its arguments twice
                const int   q   = (int) ORE_MAX(-127.0f, ORE_MIN(127.0f, x));
                p[2 + i]        = (uint8_t) (int8_t) q;
                t->v[b * 32 + i] = (double) ore_f16_to_f32(h) * q;
            }
        }
    } else {
        for (size_t b = 0; b < n / 256; ++b) {
            uint8_t * p = t->raw + b * 144;
            for (int i = 0; i < 144; ++i) p[i] = (uint8_t) rnd_u32();
            const uint16_t d = ore_f32_to_f16((float) (spread / 4.6 / 48.0)), least = ore_f32_to_f16((float) (spread * 1.6 / 48.0));
            memcpy(p, &d, 2);
            memcpy(p + 2, &least, 2);
            for (int g = 0; g < 8; ++g) {  // group scales near 48 so that a group's middle is near zero
                const int s = 44 + (int) (rnd_u32() & 7), m = 44 + (int) (rnd_u32() & 7);
                if (g < 4) {
                    p[4 + g] = (uint8_t) ((p[4 + g] & 0xc0) | s);
                    p[8 + g] = (uint8_t) ((p[8 + g] & 0xc0) | m);
                } else {
                    p[12 + g - 4] = (uint8_t) ((s & 15) | ((m & 15) << 4));
                    p[4 + g - 4]  = (uint8_t) ((p[4 + g - 4] & 63) | ((s >> 4) << 6));
                    p[8 + g - 4]  = (uint8_t) ((p[8 + g - 4] & 63) | ((m >> 4) << 6));
                }
            }
            uint8_t sc[8], mn[8];
            ore_q4k_scales(p, sc, mn);
            for (int i = 0; i < 256; ++i) {
                const int g = i / 32, q = (p[16 + (g / 2) * 32 + i % 32] >> ((g & 1) * 4)) & 15;
                t->v[b * 256 + i] = (double) ore_f16_to_f32(d) * sc[g] * q - (double) ore_f16_to_f32(least) * mn[g];
            }
        }
    }
    return t;
}

static void add_lin(network * w, const char * name, int n_in, int n_out, uint32_t type) {
    char s[48];
    snprintf(s, sizeof(s), "%s.w", name);
    add(w, s, n_in, n_out, type, 1.0 / sqrt(n_in), 0.0);
    snprintf(s, sizeof(s), "%s.b", name);
    add(w, s, n_out, 1, ORE_T_F32, 0.1, 0.0);
}

static void add_layer_lin(network * w, int l, const char * part, int n_in, int n_out, uint32_t type) {
    char s[32];
    snprintf(s, sizeof(s), "l%d.%s", l, part);
    add_lin(w, s, n_in, n_out, type);
}

static void add_layer(network * w, int l, const char * part, int n_in, int n_out, double spread, double level) {
    char s[32];
    snprintf(s, sizeof(s), "l%d.%s", l, part);
    add(w, s, n_in, n_out, ORE_T_F32, spread, level);
}

// other: the same network in other sizes, a file that names its own.
static network * make_network(uint32_t type, int unit, int other) {
    network * w  = (network *) calloc(1, sizeof(*w));
    w->width     = unit;
    w->hidden    = 64;
    w->pieces    = 40;
    w->languages = 3;
    w->stacks    = 3;
    w->c1        = other ? 32 : 16;
    w->c2        = other ? 16 : 64;
    w->c3        = other ? 32 : 128;
    w->mid       = other ? 96 : 384;
    w->head      = other ? 32 : 64;
    w->per_frame = other ? 2 : 3;
    w->att       = other ? 1 : 2;
    const int d[3] = { unit, 2 * unit, unit }, layers[3] = { 2, 2, 1 }, pair[3] = { 1, 2, 1 }, taps[3] = { 5, 3, 5 },
              up[3] = { 4 * unit, 3 * 2 * unit, 4 * unit };
    // The spectrum's own numbers are of the usual shape: a window, bands.
    tensor * win = add(w, "mel.window", 320, 1, ORE_T_F32, 0.0, 0.0);
    for (int i = 0; i < 320; ++i) {
        const float f = (float) (0.5 - 0.5 * cos(2.0 * M_PI * i / 320.0));
        memcpy(win->raw + 4 * i, &f, 4);
        win->v[i] = f;
    }
    tensor * fb = add(w, "mel.fb", 161, 64, ORE_T_F32, 0.0, 0.0);
    for (int b = 0; b < 64; ++b) {
        for (int f = 0; f < 161; ++f) {
            const float x = (float) fmax(0.0, 1.0 - fabs(f - 2.5 * b - 1.0) / 2.5);
            memcpy(fb->raw + 4 * (b * 161 + f), &x, 4);
            fb->v[b * 161 + f] = x;
        }
    }
    add_lin(w, "fe.c1", 9, w->c1, ORE_T_F32);
    add_lin(w, "fe.c2", 9 * w->c1, w->c2, ORE_T_F32);
    add_lin(w, "fe.c3", 9 * w->c2, w->c3, ORE_T_F32);
    add(w, "fe.cd.w", w->c3, 9, ORE_T_F32, 1.0 / sqrt(w->c3), 0.0);
    add(w, "fe.cd.b", w->c3, 1, ORE_T_F32, 0.1, 0.0);
    add_lin(w, "fe.cp1", w->c3, w->mid, ORE_T_F32);
    add_lin(w, "fe.cp2", w->mid, w->c3, ORE_T_F32);
    add_lin(w, "fe.out", 15 * w->c3, w->width, type);
    add(w, "lang.emb", 128, w->languages, ORE_T_F32, 0.3, 0.0);
    int l = 0;
    for (int s = 0; s < 3; ++s) {
        char name[32];
        w->d[s] = d[s], w->layers[s] = layers[s], w->pair[s] = pair[s], w->taps[s] = taps[s], w->up[s] = up[s];
        snprintf(name, sizeof(name), "s%d.proj", s);
        add(w, name, w->width * pair[s], d[s], type, 1.0 / sqrt(w->width * pair[s]), 0.0);
        snprintf(name, sizeof(name), "s%d.back", s);
        add(w, name, d[s], w->width * pair[s], type, 1.0 / sqrt(d[s]), 0.0);
        snprintf(name, sizeof(name), "s%d.rs", s);
        add(w, name, layers[s] + 1, 1, ORE_T_F32, 0.1, 0.5);
        snprintf(name, sizeof(name), "s%d.in", s);
        add(w, name, 1, 1, ORE_T_F32, 0.0, 0.7);
        for (int i = 0; i < layers[s]; ++i, ++l) {
            add_layer_lin(w, l, "ff1a", d[s], up[s], type);
            add_layer_lin(w, l, "ff1b", up[s], d[s], type);
            add_layer_lin(w, l, "ff2a", d[s], up[s], type);
            add_layer_lin(w, l, "ff2b", up[s], d[s], type);
            add_layer_lin(w, l, "qk", d[s], w->att * d[s], type);
            add_layer_lin(w, l, "vg", d[s], 3 * w->att * d[s] / 2, type);
            add_layer_lin(w, l, "ao", w->att * d[s] / 2, d[s], type);
            add_layer_lin(w, l, "ca", d[s], 2 * d[s], type);
            add_layer_lin(w, l, "cb", d[s], d[s], type);
            add_layer(w, l, "an", d[s], 1, 0.2, 1.0);
            add_layer(w, l, "no", d[s], 1, 0.2, 1.0);
            add_layer(w, l, "wm", d[s], 1, 0.2, 0.0);
            add_layer(w, l, "dw.w", d[s], taps[s], 0.4, 0.0);
            add_layer(w, l, "dw.b", d[s], 1, 0.1, 0.0);
            if (l % 2 == 1) {
                snprintf(name, sizeof(name), "film.%d", l);
                char part[40];
                snprintf(part, sizeof(part), "%s.w", name);
                add(w, part, 128, 2 * d[s], ORE_T_F32, 0.03, 0.0);
                snprintf(part, sizeof(part), "%s.b", name);
                add(w, part, 2 * d[s], 1, ORE_T_F32, 0.1, 0.0);
            }
        }
    }
    tensor *    norm = add(w, "out.norm", 2, 1, ORE_T_F32, 0.0, 0.0);
    const float on[2] = { 0.9f, 1e-3f };
    memcpy(norm->raw, on, 8);
    norm->v[0] = on[0], norm->v[1] = on[1];
    add_lin(w, "fuse.a", w->width, 2 * w->width, type);
    add(w, "fuse.a.lang", 128, 2 * w->width, ORE_T_F32, 0.05, 0.0);
    add_lin(w, "fuse.b", 2 * w->width, w->width, type);
    const int h = w->hidden, v = w->pieces + 1;
    add(w, "e2e.embed", h, v, ORE_T_F32, 1.0, 0.0);
    add(w, "e2e.wx", h, 4 * h, ORE_T_F32, 0.3, 0.0);
    add(w, "e2e.wh", h, 4 * h, ORE_T_F32, 0.3, 0.0);
    add(w, "e2e.wb", 4 * h, 1, ORE_T_F32, 0.1, 0.0);
    add_lin(w, "e2e.pred", h, h, ORE_T_F32);
    add_lin(w, "e2e.enc", w->width, h, ORE_T_F32);
    add(w, "e2e.out.w", h, v, ORE_T_F32, 0.3, 0.0);
    tensor * out_b = add(w, "e2e.out.b", v, 1, ORE_T_F32, 0.1, 0.0);
    const float quiet = 2.5f;  // most steps write nothing
    memcpy(out_b->raw + 4 * (v - 1), &quiet, 4);
    out_b->v[v - 1] = quiet;
    return w;
}

static void free_network(network * w) {
    for (int i = 0; i < w->n; ++i) {
        free(w->t[i].v);
        free(w->t[i].raw);
    }
    free(w);
}

static const char * piece_text(int i, char out[16]) {
    if (i == 0) return "<unk>";
    if (i == 1) return "<s>";
    if (i == 2) return "\xe2\x96\x81";
    if (i == 3) return ",";
    snprintf(out, 16, "%s%c%c", i % 2 ? "" : "\xe2\x96\x81", 'a' + i % 26, 'a' + i / 26);
    return out;
}
static uint32_t piece_type(int i) { return i == 0 ? 2 : i == 1 ? 3 : 1; }

typedef struct {
    uint8_t * p;
    size_t    n, cap;
} bytes;
static void put(bytes * b, const void * p, size_t n) {
    if (b->n + n > b->cap) {
        b->cap = 2 * (b->n + n);
        b->p   = (uint8_t *) realloc(b->p, b->cap);
    }
    memcpy(b->p + b->n, p, n);
    b->n += n;
}
static void put32(bytes * b, uint32_t v) { put(b, &v, 4); }
static void put64(bytes * b, uint64_t v) { put(b, &v, 8); }
static void put_name(bytes * b, const char * s) {
    put64(b, strlen(s));
    put(b, s, strlen(s));
}

// The file. *header: where the weights begin.
static bytes serialize(const network * w, size_t * header) {
    bytes b = { NULL, 0, 0 };
    put(&b, "GGUF", 4);
    put32(&b, 3);
    put64(&b, (uint64_t) w->n);
    put64(&b, w->head == 64 ? 4 : 6);
    if (w->head != 64) {
        put_name(&b, "attention.head");
        put32(&b, 4);
        put32(&b, (uint32_t) w->head);
        put_name(&b, "e2e.per_frame");
        put32(&b, 4);
        put32(&b, (uint32_t) w->per_frame);
    }
    put_name(&b, "general.architecture");
    put32(&b, 8);
    put_name(&b, "zapformer-rnnt");
    put_name(&b, "general.alignment");
    put32(&b, 4);
    put32(&b, 64);
    put_name(&b, "e2e.pieces");
    put32(&b, 9);
    put32(&b, 8);
    put64(&b, (uint64_t) w->pieces);
    char s[16];
    for (int i = 0; i < w->pieces; ++i) put_name(&b, piece_text(i, s));
    put_name(&b, "e2e.types");
    put32(&b, 9);
    put32(&b, 5);
    put64(&b, (uint64_t) w->pieces);
    for (int i = 0; i < w->pieces; ++i) put32(&b, piece_type(i));
    uint64_t at = 0;
    for (int i = 0; i < w->n; ++i) {
        const tensor * t = &w->t[i];
        put_name(&b, t->name);
        put32(&b, t->n_out > 1 ? 2 : 1);
        put64(&b, (uint64_t) t->n_in);
        if (t->n_out > 1) put64(&b, (uint64_t) t->n_out);
        put32(&b, t->type);
        put64(&b, at);
        at += (t->bytes + 63) / 64 * 64;
    }
    const uint8_t zero[64] = { 0 };
    put(&b, zero, (64 - b.n % 64) % 64);
    *header = b.n;
    for (int i = 0; i < w->n; ++i) {
        put(&b, w->t[i].raw, w->t[i].bytes);
        put(&b, zero, (64 - w->t[i].bytes % 64) % 64);
    }
    return b;
}

static int write_file(const char * path, const uint8_t * p, size_t n) {
    FILE * f = fopen(path, "wb");
    if (!f) return 0;
    const size_t w = fwrite(p, 1, n, f);
    return fclose(f) == 0 && w == n;
}

// ---- the definition, step by step -----------------------------------------------------

static double act(double x, int which) {
    if (which == ACT_NONE) return x;
    if (which == ACT_RELU) return x > 0 ? x : 0;
    const int    a = which == ACT_A;
    const double u = (a ? 0.683202862739563 : 0.639521598815918) * x - (a ? 0.31602001190185547 : 2.087040662765503);
    return u / (1 + exp(-u)) - (a ? 0.012898006476461887 : 0.021007252857089043) * x +
           (a ? 0.133248575988922 : 0.2303316444158554);
}
static double sig(double x) { return 1 / (1 + exp(-x)); }

static double * room(size_t n) { return (double *) calloc(n, sizeof(double)); }

// [T][n_in] -> [T][n_out], a new array
static double * times(const double * m, const double * b, int n_in, int n_out, const double * x, int T, int which) {
    double * y = room((size_t) T * n_out);
    for (int t = 0; t < T; ++t) {
        for (int o = 0; o < n_out; ++o) {
            double s = b ? b[o] : 0;
            for (int i = 0; i < n_in; ++i) s += m[(size_t) o * n_in + i] * x[(size_t) t * n_in + i];
            y[(size_t) t * n_out + o] = act(s, which);
        }
    }
    return y;
}
static double * lin(const network * w, const char * name, int l, int n_in, int n_out, const double * x, int T,
                    int which) {
    char a[32], b[32];
    snprintf(a, sizeof(a), "%s.w", name);
    snprintf(b, sizeof(b), "%s.b", name);
    return times(V(w, a, l), V(w, b, l), n_in, n_out, x, T, which);
}
static void grow(double * x, double * y, size_t n) {  // x += y, and y is done with
    for (size_t i = 0; i < n; ++i) x[i] += y[i];
    free(y);
}
static double * turned(const double * x, int T, int F, int C, int To, int Fo, int Co, int st, int lt, int lf,
                       const double * m, const double * b) {
    double * y = room((size_t) To * Fo * Co);
    for (int t = 0; t < To; ++t) for (int f = 0; f < Fo; ++f) for (int o = 0; o < Co; ++o) {
        double s = b[o];
        for (int c = 0; c < C; ++c) for (int i = 0; i < 9; ++i) {
            const int a = t * st + i / 3 - lt, q = f * st + i % 3 - lf;
            if (a >= 0 && a < T && q >= 0 && q < F) s += m[(size_t) o * C * 9 + c * 9 + i] * x[((size_t) a * F + q) * C + c];
        }
        y[((size_t) t * Fo + f) * Co + o] = act(s, ACT_A);
    }
    return y;
}

// The projection [T][hidden] by the definition, a new array.
static double * definition(const network * w, const float * pcm, int n, int * frames) {
    const int T1 = (n - 320) / 160 + 1, T2 = (T1 + 1) / 2, T3 = (T2 + 1) / 2, W = w->width;
    const int c1 = w->c1, c2 = w->c2, c3 = w->c3, flat = 15 * c3;
    const double * win = V(w, "mel.window", 0), * bank = V(w, "mel.fb", 0);
    double *       mel = room((size_t) T1 * 64);
    for (int t = 0; t < T1; ++t) {
        double power[161];
        for (int k = 0; k < 161; ++k) {
            double re = 0, im = 0;
            for (int i = 0; i < 320; ++i) {
                const double a = 2 * M_PI * k * i / 320.0, x = (double) pcm[t * 160 + i] * win[i];
                re += cos(a) * x;
                im -= sin(a) * x;
            }
            power[k] = re * re + im * im;
        }
        for (int b = 0; b < 64; ++b) {
            double s = 0;
            for (int k = 0; k < 161; ++k) s += bank[b * 161 + k] * power[k];
            mel[t * 64 + b] = log(s < 1e-9 ? 1e-9 : s > 1e9 ? 1e9 : s);
        }
    }
    double * a = turned(mel, T1, 64, 1, T1, 64, c1, 1, 2, 1, V(w, "fe.c1.w", 0), V(w, "fe.c1.b", 0));
    double * b = turned(a, T1, 64, c1, T2, 31, c2, 2, 1, 0, V(w, "fe.c2.w", 0), V(w, "fe.c2.b", 0));
    double * c = turned(b, T2, 31, c2, T3, 15, c3, 2, 1, 0, V(w, "fe.c3.w", 0), V(w, "fe.c3.b", 0));
    double * m = room((size_t) T3 * flat);
    const double * dw = V(w, "fe.cd.w", 0), * db = V(w, "fe.cd.b", 0);
    for (int t = 0; t < T3; ++t) for (int f = 0; f < 15; ++f) for (int ch = 0; ch < c3; ++ch) {
        double s = db[ch];
        for (int i = 0; i < 9; ++i) {
            const int tt = t + i / 3 - 2, ff = f + i % 3 - 1;
            if (tt >= 0 && ff >= 0 && ff < 15) s += dw[i * c3 + ch] * c[(tt * 15 + ff) * c3 + ch];
        }
        m[(t * 15 + f) * c3 + ch] = s;
    }
    double * up = lin(w, "fe.cp1", 0, c3, w->mid, m, T3 * 15, ACT_B);
    double * down = lin(w, "fe.cp2", 0, w->mid, c3, up, T3 * 15, ACT_NONE);
    grow(c, down, (size_t) T3 * flat);
    for (int t = 0; t < T3; ++t) for (int f = 0; f < 15; ++f) for (int ch = 0; ch < c3; ++ch)
        m[t * flat + ch * 15 + f] = c[t * flat + f * c3 + ch];
    double * x = lin(w, "fe.out", 0, flat, W, m, T3, ACT_NONE);
    x          = (double *) realloc(x, (size_t) (T3 + 1) * W * sizeof(double));
    memset(x + T3 * W, 0, (size_t) W * sizeof(double));
    free(mel), free(a), free(b), free(c), free(m), free(up);

    const double * lang = V(w, "lang.emb", 0);
    int            l    = 0;
    for (int s = 0; s < w->stacks; ++s) {
        const int      d = w->d[s], A = w->att * d / 2, H = w->head, T = (T3 + w->pair[s] - 1) / w->pair[s], in = W * w->pair[s];
        const double * share = V(w, "s%d.rs", s), first = V(w, "s%d.in", s)[0];
        double *       v = times(V(w, "s%d.proj", s), NULL, in, d, x, T, ACT_NONE), * sum = room((size_t) T * d);
        for (int i = 0; i < T * d; ++i) sum[i] = share[0] * v[i], v[i] *= first;
        for (int k = 0; k < w->layers[s]; ++k, ++l) {
            double * r = room((size_t) T * d);
            memcpy(r, v, (size_t) T * d * sizeof(double));
            double * h = lin(w, "l%d.ff1a", l, d, w->up[s], v, T, ACT_A);
            grow(v, lin(w, "l%d.ff1b", l, w->up[s], d, h, T, ACT_NONE), (size_t) T * d);
            free(h);
            // attention: scores from what the layer began with
            double *       q  = room((size_t) T * d);
            const double * an = V(w, "l%d.an", l);
            for (int t = 0; t < T; ++t) {
                double p = 0;
                for (int i = 0; i < d; ++i) p += r[t * d + i] * r[t * d + i];
                for (int i = 0; i < d; ++i) q[t * d + i] = r[t * d + i] / sqrt(p / d + 1e-6) * an[i];
            }
            double * qk = lin(w, "l%d.qk", l, d, 2 * A, q, T, ACT_NONE), * vg = lin(w, "l%d.vg", l, d, 3 * A, v, T, ACT_NONE);
            for (int t = 0; t < T; ++t) for (int hd = 0; hd < 2 * A / H; ++hd) for (int i = 0; i < H / 2; ++i) {
                double *     p = qk + t * 2 * A + hd * H + 2 * i, x0 = p[0], x1 = p[1];
                const double g = t * pow(10000.0, -2.0 * i / H);
                p[0]           = x0 * cos(g) - x1 * sin(g);
                p[1]           = x0 * sin(g) + x1 * cos(g);
            }
            double * o = room((size_t) T * d);
            for (int hd = 0; hd < A / H; ++hd) for (int t = 0; t < T; ++t) {
                double e[512], top = -1e300, all = 0;
                for (int u = 0; u < T; ++u) {
                    e[u] = 0;
                    for (int i = 0; i < H; ++i) e[u] += qk[t * 2 * A + hd * H + i] * qk[u * 2 * A + A + hd * H + i];
                    e[u] /= sqrt(H);
                    top = fmax(top, e[u]);
                }
                for (int u = 0; u < T; ++u) all += e[u] = exp(e[u] - top);
                for (int i = 0; i < H; ++i) {
                    double z = 0;
                    for (int u = 0; u < T; ++u) z += e[u] / all * vg[u * 3 * A + hd * H + i] * sig(vg[u * 3 * A + A + hd * H + i]);
                    o[t * A + hd * H + i] = z * sig(vg[t * 3 * A + 2 * A + hd * H + i]);
                }
            }
            grow(v, lin(w, "l%d.ao", l, A, d, o, T, ACT_NONE), (size_t) T * d);
            // convolution, with the clip's mean
            double *       g  = lin(w, "l%d.ca", l, d, 2 * d, v, T, ACT_NONE);
            const double * tw = V(w, "l%d.dw.w", l), * tb = V(w, "l%d.dw.b", l), * mw = V(w, "l%d.wm", l);
            for (int i = 0; i < d; ++i) {
                double mean = 0;
                for (int t = 0; t < T; ++t) mean += g[t * 2 * d + i] / T;
                for (int t = 0; t < T; ++t) {
                    double z = tb[i] + mean * mw[i];
                    for (int j = 0; j < w->taps[s]; ++j) {
                        const int u = t + j - w->taps[s] / 2;
                        if (u >= 0 && u < T) z += tw[j * d + i] * g[u * 2 * d + i];
                    }
                    o[t * d + i] = act(z * sig(g[t * 2 * d + d + i]), ACT_A);
                }
            }
            grow(v, lin(w, "l%d.cb", l, d, d, o, T, ACT_NONE), (size_t) T * d);
            h = lin(w, "l%d.ff2a", l, d, w->up[s], v, T, ACT_A);
            grow(v, lin(w, "l%d.ff2b", l, w->up[s], d, h, T, ACT_NONE), (size_t) T * d);
            // the end: a quarter of the change, a norm, the language
            const double * no = V(w, "l%d.no", l);
            for (int t = 0; t < T; ++t) {
                double p = 0;
                for (int i = 0; i < d; ++i) {
                    v[t * d + i] = r[t * d + i] + 0.25 * (v[t * d + i] - r[t * d + i]);
                    p += v[t * d + i] * v[t * d + i];
                }
                for (int i = 0; i < d; ++i) {
                    double z = v[t * d + i] / sqrt(p / d + 1e-6) * no[i];
                    if (l % 2 == 1) {
                        const double * fw = V(w, "film.%d.w", l), * fb = V(w, "film.%d.b", l);
                        double         scale = 1 + fb[i], shift = fb[d + i];
                        for (int j = 0; j < 128; ++j) scale += fw[i * 128 + j] * lang[j], shift += fw[(d + i) * 128 + j] * lang[j];
                        z = z * scale + shift;
                    }
                    v[t * d + i] = z;
                    sum[t * d + i] += share[k + 1] * z;
                }
            }
            free(r), free(h), free(q), free(qk), free(vg), free(o), free(g);
        }
        double * back = times(V(w, "s%d.back", s), NULL, d, in, sum, T, ACT_NONE);
        grow(x, back, (size_t) T3 * W);
        free(v), free(sum);
    }
    const double * norm = V(w, "out.norm", 0), * fold = V(w, "fuse.a.lang", 0);
    for (int t = 0; t < T3; ++t) {
        double p = 0;
        for (int i = 0; i < W; ++i) p += x[t * W + i] * x[t * W + i];
        for (int i = 0; i < W; ++i) x[t * W + i] *= norm[0] / sqrt(p / W + norm[1] * norm[1]);
    }
    double * u = lin(w, "fuse.a", 0, W, 2 * W, x, T3, ACT_NONE);
    for (int t = 0; t < T3; ++t) for (int i = 0; i < 2 * W; ++i) {
        for (int j = 0; j < 128; ++j) u[t * 2 * W + i] += fold[i * 128 + j] * lang[j];
        u[t * 2 * W + i] = fmax(0.0, u[t * 2 * W + i]);
    }
    grow(x, lin(w, "fuse.b", 0, 2 * W, W, u, T3, ACT_NONE), (size_t) T3 * W);
    double * out = lin(w, "e2e.enc", 0, W, w->hidden, x, T3, ACT_NONE);
    free(u), free(x);
    *frames = T3;
    return out;
}

typedef struct {
    char   text[128];
    int    f0, f1;
    double begin, end, cert;
} ref_word;

// The words (and per-word timestamps & weakest-piece certainty) of a projection, by the definition.
static int words_by_definition(const network * w, const float * proj, int T, int n_samples, char * out,
                               ref_word * rw, int max_rw) {
    const int      n = w->hidden, V1 = w->pieces + 1;
    const double * E = V(w, "e2e.embed", 0), * wx = V(w, "e2e.wx", 0), * wh = V(w, "e2e.wh", 0), * wb = V(w, "e2e.wb", 0);
    const double * pw = V(w, "e2e.pred.w", 0), * pb = V(w, "e2e.pred.b", 0), * ow = V(w, "e2e.out.w", 0), * ob = V(w, "e2e.out.b", 0);
    double         h[64] = { 0 }, c[64] = { 0 }, p[64];
    int            last = -1, here = 0, nrw = 0;
    size_t         len = 0;
    for (int t = 0, fresh = 1; t < T;) {
        if (fresh) {
            double g[256];
            for (int i = 0; i < 4 * n; ++i) {
                g[i] = wb[i];
                for (int j = 0; j < n; ++j) g[i] += wh[i * n + j] * h[j] + (last >= 0 ? wx[i * n + j] * E[last * n + j] : 0);
            }
            for (int i = 0; i < n; ++i) c[i] = sig(g[n + i]) * c[i] + sig(g[i]) * tanh(g[2 * n + i]);
            for (int i = 0; i < n; ++i) h[i] = sig(g[3 * n + i]) * tanh(c[i]);
            for (int i = 0; i < n; ++i) {
                p[i] = pb[i];
                for (int j = 0; j < n; ++j) p[i] += pw[i * n + j] * h[j];
            }
        }
        int    best = 0;
        double top  = -1e300;
        double logits[256];
        for (int v = 0; v < V1; ++v) {
            double s = ob[v];
            for (int i = 0; i < n; ++i) s += ow[v * n + i] * fmax(0.0, proj[t * n + i] + p[i]);
            logits[v] = s;
            if (s > top) top = s, best = v;
        }
        fresh = best != V1 - 1;
        if (fresh) {
            double lsum = 0.0;
            for (int v = 0; v < V1; ++v) lsum += exp(logits[v] - top);
            const double prob = 1.0 / lsum;
            char         s[16];
            const char * q = piece_text(best, s);
            const uint32_t pt = piece_type(best);
            if (pt == 2) {
                if (rw && nrw < max_rw) {
                    rw[nrw].text[0] = 0;
                    rw[nrw].f0 = rw[nrw].f1 = t;
                    rw[nrw].cert = prob;
                    ++nrw;
                }
                q = "\xe2\x96\x81";
            } else if (pt == 3) {
                q = "";
            } else if (rw) {
                const char * r   = q;
                const int    sp  = strncmp(r, "\xe2\x96\x81", 3) == 0;
                while (strncmp(r, "\xe2\x96\x81", 3) == 0) r += 3;
                if ((sp || nrw == 0) && nrw < max_rw) {
                    snprintf(rw[nrw].text, sizeof(rw[nrw].text), "%s", r);
                    rw[nrw].f0 = rw[nrw].f1 = t;
                    rw[nrw].cert = prob;
                    ++nrw;
                } else if (nrw > 0) {
                    size_t cur = strlen(rw[nrw - 1].text);
                    snprintf(rw[nrw - 1].text + cur, sizeof(rw[nrw - 1].text) - cur, "%s", r);
                    rw[nrw - 1].f1 = t;
                    if (prob < rw[nrw - 1].cert) rw[nrw - 1].cert = prob;
                }
            }
            if (strncmp(q, "\xe2\x96\x81", 3) == 0) {
                if (len && out[len - 1] != ' ') out[len++] = ' ';
                q += 3;
            }
            memcpy(out + len, q, strlen(q));
            len += strlen(q);
            last = best;
            if (++here < w->per_frame) continue;
        }
        ++t;
        here = 0;
    }
    while (len && out[len - 1] == ' ') --len;
    out[len] = 0;
    int kept = 0;
    if (rw) {
        const double shift = T > 0 ? ((double) n_samples / 16000.0 / (double) T) : 0.0;
        for (int i = 0; i < nrw; ++i) {
            if (!rw[i].text[0]) continue;
            rw[i].begin = rw[i].f0 * shift;
            rw[i].end   = (rw[i].f1 + 1) * shift;
            rw[kept++]  = rw[i];
        }
    }
    return kept;
}

// ---- the checks -------------------------------------------------------------------------

static float * make_clip(int n) {
    float * p = (float *) malloc((size_t) n * sizeof(float));
    double  a = 0;
    for (int i = 0; i < n; ++i) {
        a += 2 * M_PI * (200 + 150 * sin(i / 2300.0)) / 16000.0;
        p[i] = (float) ((0.2 * sin(a) + 0.1 * sin(3 * a)) * (0.5 + 0.5 * sin(i / 900.0)) + 0.01 * rnd_f());
    }
    return p;
}

// The largest difference, against the spread of the values.
static double distance(const float * a, const double * b, size_t n) {
    double worst = 0, sum = 0;
    for (size_t i = 0; i < n; ++i) {
        worst = fmax(worst, fabs(a[i] - b[i]));
        sum += b[i] * b[i];
    }
    return worst / sqrt(sum / (double) n);
}

static int stop_at, times_asked;
static int stop_now(void * user) {
    (void) user;
    return times_asked++ == stop_at;
}

static void check_network(const char * path, uint32_t type, int unit, int other, const char * what) {
    network * w = make_network(type, unit, other);
    size_t    header;
    bytes     file = serialize(w, &header);
    CHECK(write_file(path, file.p, file.n), "cannot write %s", path);
    const char *    err = NULL;
    ore_ear_model * m   = ore_ear_model_open(path, &err);
    CHECK(m != NULL, "%s: a sound file does not open: %s", what, err ? err : "?");
    if (!m) exit(1);
    ore_ear_model_read_ahead(m);

    // Quantized products round their input too, so those only come near.
    const int  exact = type == ORE_T_F32 || type == ORE_T_F16;
    const char * tables[] = { "generic", "neon", "avx512", "avx512+avx2", "avx2", "sse" };
    const int  lengths[]  = { 800, 9000, 20800, 21440 };  // the shortest, both parities of frames, more than one block
    int        wrote      = 0;
    for (int c = 0; c < 4; ++c) {
        const int n    = lengths[c];
        float *   clip = make_clip(n);
        int       T    = 0;
        double *  want = definition(w, clip, n, &T);
        float *   first = NULL;
        for (size_t k = 0; k < sizeof(tables) / sizeof(*tables); ++k) {
            for (int threads = 1; threads <= 3; threads += 2) {
                ore_ear * e = ore_ear_open_kernels(m, threads, tables[k]);
                if (!e) continue;
                CHECK(ore_ear_run(e, clip, n) == ORE_OK, "%s, %s: a reading fails", what, tables[k]);
                CHECK(e->frames == T, "%s: %d frames, not %d", what, e->frames, T);
                const size_t N   = (size_t) T * (size_t) w->hidden;
                const double off = distance(e->proj, want, N);
                CHECK(off < (exact ? 2e-3 : 0.1), "%s, %s, %d samples: %.5f from the definition", what, tables[k], n, off);
                if (!first) {
                    first = (float *) malloc(N * sizeof(float));
                    memcpy(first, e->proj, N * sizeof(float));
                }
                if (strcmp(tables[k], "sse") != 0) {
                    CHECK(memcmp(first, e->proj, N * sizeof(float)) == 0, "%s: %s with %d threads gives other bits", what,
                          tables[k], threads);
                }
                char     text[4096];
                ref_word rw[512];
                const int nw = words_by_definition(w, e->proj, T, n, text, rw, 512);
                CHECK(strcmp(text, ore_ear_text(e)) == 0, "%s: other words than by the definition", what);
                CHECK(ore_ear_word_count(e) == nw, "%s: word count %d != %d", what, ore_ear_word_count(e), nw);
                for (int wi = 0; wi < nw && wi < ore_ear_word_count(e); ++wi) {
                    ore_ear_word ew;
                    CHECK(ore_ear_word_at(e, wi, &ew) == 1, "%s: word_at %d failed", what, wi);
                    CHECK(strcmp(ew.text, rw[wi].text) == 0, "%s: word %d '%s' != '%s'", what, wi, ew.text, rw[wi].text);
                    CHECK(fabs(ew.begin - rw[wi].begin) < 1e-4 && fabs(ew.end - rw[wi].end) < 1e-4,
                          "%s: word %d time mismatch", what, wi);
                    CHECK(fabs(ew.certainty - rw[wi].cert) < 1e-4, "%s: word %d certainty %.5f != %.5f", what, wi,
                          ew.certainty, rw[wi].cert);
                }
                ore_ear_word dummy;
                CHECK(!ore_ear_word_at(e, -1, &dummy) && !ore_ear_word_at(e, nw, &dummy) && !ore_ear_word_at(e, 0, NULL),
                      "%s: out-of-range word_at succeeded", what);
                CHECK(strstr(ore_ear_text(e), "  ") == NULL && strchr(ore_ear_text(e), '<') == NULL,
                      "%s: a double space or a control piece in the text", what);
                wrote += (int) strlen(ore_ear_text(e));
                ore_ear_close(e);
            }
        }
#if ORE_EAR_METAL
        ore_ear * e = ore_ear_open(m, 2);
        if (e && ore_ear_uses_gpu(e)) {
            CHECK(ore_ear_run(e, clip, n) == ORE_OK, "%s: the graphics processor fails", what);
            const double off = distance(e->proj, want, (size_t) T * (size_t) w->hidden);
            CHECK(off < (exact ? 0.03 : 0.05), "%s, Metal, %d samples: %.5f from the definition", what, n, off);
            float * once = (float *) malloc((size_t) T * (size_t) w->hidden * sizeof(float));
            memcpy(once, e->proj, (size_t) T * (size_t) w->hidden * sizeof(float));
            CHECK(ore_ear_run(e, clip, n) == ORE_OK && memcmp(once, e->proj, (size_t) T * (size_t) w->hidden * sizeof(float)) == 0,
                  "%s: a second reading on the graphics processor differs", what);
            free(once);
            CHECK(copied_pages(ore_gguf_base(m->g), ore_gguf_file_bytes(m->g)) == 0,
                  "%s: the graphics processor made its own copy of the model file", what);
            ore_ear_set_gpu_enabled(e, 0);
            CHECK(!ore_ear_uses_gpu(e) && ore_ear_run(e, clip, n) == ORE_OK &&
                      memcmp(first, e->proj, (size_t) T * (size_t) w->hidden * sizeof(float)) == 0,
                  "%s: turned off, the graphics processor is still used", what);
        }
        ore_ear_close(e);
#endif
        free(first);
        free(want);
        free(clip);
    }
    CHECK(wrote > 20, "%s: the made-up network hardly writes (%d letters)", what, wrote);
    ore_ear_model_close(m);
    free(file.p);
    free_network(w);
}

// What a reading may be handed and must take calmly.
static void check_arguments(const char * path) {
    const char * err = "x";
    CHECK(ore_ear_model_open(NULL, &err) == NULL && err, "no path opens");
    CHECK(ore_ear_model_open("/nowhere/at/all.gguf", &err) == NULL && err, "a missing file opens");
    CHECK(ore_ear_open(NULL, 1) == NULL, "no model opens");
    ore_ear_model * m = ore_ear_model_open(path, NULL);
    ore_ear *       e = ore_ear_open(m, 2);
    float           few[319] = { 0 };
    CHECK(ore_ear_run(NULL, few, 1) == ORE_ERR_INVALID && ore_ear_run(e, NULL, 5) == ORE_ERR_INVALID &&
              ore_ear_run(e, few, -1) == ORE_ERR_INVALID && ore_ear_run(e, few, 60 * 16000 + 1) == ORE_ERR_INVALID,
          "nonsense is not refused");
    CHECK(ore_ear_run(e, NULL, 0) == ORE_OK && !*ore_ear_text(e), "nothing to read");
    CHECK(ore_ear_run(e, few, 319) == ORE_OK && !*ore_ear_text(e), "too short to read");
    // Silence, and samples no microphone gives.
    float * odd = (float *) calloc(16000, sizeof(float));
    CHECK(ore_ear_run(e, odd, 16000) == ORE_OK, "silence");
    for (int i = 0; i < 16000; ++i) odd[i] = i % 3 ? 1e30f : -1e30f;
    CHECK(ore_ear_run(e, odd, 16000) == ORE_OK, "huge samples");
    for (int i = 0; i < 16000; ++i) odd[i] = NAN;
    CHECK(ore_ear_run(e, odd, 16000) == ORE_OK, "samples that are no numbers");
    free(odd);
    CHECK(!*ore_ear_text(NULL) && !ore_ear_uses_gpu(NULL), "NULL");
    ore_ear_trim(NULL);
    ore_ear_close(NULL);
    ore_ear_model_close(NULL);
    ore_ear_close(e);
    ore_ear_model_close(m);
}

// Stopped at every place it asks, on both processors.
static void check_stops(const char * path) {
    ore_ear_model * m    = ore_ear_model_open(path, NULL);
    float *         clip = make_clip(20800);
    for (int gpu = 0; gpu < 2; ++gpu) {
        ore_ear * e = ore_ear_open(m, 2);
        ore_ear_set_gpu_enabled(e, gpu);
        CHECK(ore_ear_run(e, clip, 20800) == ORE_OK, "a reading fails");
        char * whole = (char *) malloc(strlen(ore_ear_text(e)) + 1);
        strcpy(whole, ore_ear_text(e));
        ore_ear_set_abort(e, stop_now, NULL);
        int places = 0;
        for (stop_at = 0;; ++stop_at) {
            times_asked           = 0;
            const ore_status done = ore_ear_run(e, clip, 20800);
            if (done == ORE_OK) break;
            ++places;
            CHECK(done == ORE_ERR_ABORTED && !*ore_ear_text(e), "stopped at %d: status %d or some text", stop_at, done);
        }
        CHECK(places >= 4, "a reading asks only %d times whether to stop", places);
        CHECK(strcmp(whole, ore_ear_text(e)) == 0, "other words after readings that were stopped");
        free(whole);
        ore_ear_close(e);
    }
    free(clip);
    ore_ear_model_close(m);
}

// Every allocation refused once: an error, and the next reading is whole.
static void check_memory(const char * path) {
    float * clip = make_clip(9000);
    long    n    = 0;
    for (refuse_at = 0;; ++refuse_at) {
        asked               = 0;
        const char *    err = NULL;
        ore_ear_model * m   = ore_ear_model_open(path, &err);
        if (m) {
            ore_ear_model_close(m);
            break;
        }
        CHECK(err && strcmp(err, "out of memory") == 0, "allocation %ld of opening: %s", refuse_at, err ? err : "no reason");
        ++n;
    }
    CHECK(n >= 6, "opening allocates only %ld times", n);
    refuse_at         = -1;
    ore_ear_model * m = ore_ear_model_open(path, NULL);
    for (int gpu = 0; gpu < 2; ++gpu) {
        for (refuse_at = 0, n = 0;; ++refuse_at) {
            asked       = 0;
            ore_ear * e = ore_ear_open(m, 3);
            if (!e) {
                ++n;
                continue;
            }
            ore_ear_set_gpu_enabled(e, gpu);
            const ore_status st = ore_ear_run(e, clip, 9000);
            if (st == ORE_OK) {
                ore_ear_close(e);
                break;
            }
            CHECK(st == ORE_ERR_MEMORY && !*ore_ear_text(e), "allocation %ld: status %d or some text", refuse_at, st);
            const long at = refuse_at;
            refuse_at     = -1;
            CHECK(ore_ear_run(e, clip, 9000) == ORE_OK, "allocation %ld: the next reading fails too", at);
            refuse_at = at;
            ore_ear_close(e);
            ++n;
        }
        CHECK(n >= 10, "a reading allocates only %ld times", n);
    }
    refuse_at = -1;
    // Trimmed, a session starts again from nothing.
    ore_ear * e = ore_ear_open(m, 2);
    CHECK(ore_ear_run(e, clip, 9000) == ORE_OK, "a reading fails");
    char * text = (char *) malloc(strlen(ore_ear_text(e)) + 1);
    strcpy(text, ore_ear_text(e));
    ore_ear_trim(e);
    CHECK(ore_ear_run(e, clip, 9000) == ORE_OK && strcmp(text, ore_ear_text(e)) == 0, "other words after a trim");
    free(text);
    ore_ear_close(e);
    ore_ear_model_close(m);
    free(clip);
}

// Files cut short, with a tensor gone or of another size, and with single
// bytes changed all over the tables. Refused, or read without harm.
static void check_damage(const char * path) {
    network * w = make_network(ORE_T_Q8_0, 64, 0);
    size_t    header;
    bytes     file = serialize(w, &header);
    float *   clip = make_clip(3000);
    int       opened = 0;
    for (size_t cut = 0; cut < file.n; cut += cut < header ? 97 : 40961) {
        write_file(path, file.p, cut);
        ore_ear_model * m = ore_ear_model_open(path, NULL);
        opened += m != NULL;
        ore_ear_model_close(m);
    }
    write_file(path, file.p, file.n - 64 - w->t[w->n - 1].bytes);
    opened += ore_ear_model_open(path, NULL) != NULL;
    CHECK(opened == 0, "%d files that were cut short open", opened);

    for (int i = 0; i < w->n; ++i) {
        size_t    h2;
        tensor *  t   = &w->t[i];
        const int lang = strncmp(t->name, "film", 4) == 0;
        t->name[0] ^= 1;
        bytes other = serialize(w, &h2);
        t->name[0] ^= 1;
        write_file(path, other.p, other.n);
        ore_ear_model * m = ore_ear_model_open(path, NULL);
        // A layer without its language's scale is a layer of another network.
        CHECK(m == NULL || (lang && strstr(t->name, ".w")), "without %s the file opens", t->name);
        ore_ear_model_close(m);
        free(other.p);
        if (t->type != ORE_T_F32) continue;
        t->n_in += 1;  // one more than there are
        other = serialize(w, &h2);
        t->n_in -= 1;
        write_file(path, other.p, other.n);
        m = ore_ear_model_open(path, NULL);
        CHECK(m == NULL, "with one more of %s the file opens", t->name);
        ore_ear_model_close(m);
        free(other.p);
    }

    int read = 0;
    for (int i = 0; i < 1500; ++i) {
        const size_t  at  = (rnd_u32() * 251u + rnd_u32()) % header;
        const uint8_t was = file.p[at];
        file.p[at] ^= (uint8_t) (1u << (rnd_u32() & 7));
        write_file(path, file.p, file.n);
        file.p[at]        = was;
        ore_ear_model * m = ore_ear_model_open(path, NULL);
        ore_ear *       e = m ? ore_ear_open_kernels(m, 1, NULL) : NULL;
        if (e) read += ore_ear_run(e, clip, 3000) == ORE_OK;
        ore_ear_close(e);
        ore_ear_model_close(m);
    }
    printf("1500 files with one bit changed in the tables: %d still read, none did harm\n", read);
    free(clip);
    free(file.p);
    free_network(w);
}

// ---- Voice Lock ("OREARLK1") synthetic checks --------------------------------------

typedef struct {
    int      n_layers, W, film_rank, adapter_rank, owner_proj_dim, late_hidden;
    int      d[EAR_MAX_LAYERS], stride[EAR_MAX_LAYERS];
    double * l_fw1[EAR_MAX_LAYERS], * l_fb1[EAR_MAX_LAYERS], * l_fw2[EAR_MAX_LAYERS], * l_fb2[EAR_MAX_LAYERS];
    double * l_afw[EAR_MAX_LAYERS], * l_afb[EAR_MAX_LAYERS];
    double * l_nw[EAR_MAX_LAYERS], * l_nb[EAR_MAX_LAYERS], * l_dw[EAR_MAX_LAYERS], * l_db[EAR_MAX_LAYERS];
    double * l_adw[EAR_MAX_LAYERS], * l_adb[EAR_MAX_LAYERS], * l_uw[EAR_MAX_LAYERS], * l_ub[EAR_MAX_LAYERS];
    double * l_sw[EAR_MAX_LAYERS], * l_sb[EAR_MAX_LAYERS];
    double * lf_fw1, * lf_fb1, * lf_fw2, * lf_fb2, * lf_opw, * lf_opb, * lf_wo;
    double * lf_nw, * lf_nb, * lf_wy, * lf_wf, * lf_mb, * lf_ow, * lf_ob, * lf_sw, * lf_sb;
} synth_lock;

static double * rand_arr(size_t n, double spread, double level) {
    double * p = (double *) malloc(n * sizeof(double));
    for (size_t i = 0; i < n; ++i) p[i] = level + spread * rnd_f();
    return p;
}

static synth_lock * make_synth_lock(const network * w) {
    synth_lock * lk    = (synth_lock *) calloc(1, sizeof(*lk));
    lk->W              = w->width;
    lk->film_rank      = 32;
    lk->adapter_rank   = 32;
    lk->owner_proj_dim = 32;
    lk->late_hidden    = 64;
    int idx            = 0;
    for (int s = 0; s < w->stacks; ++s) {
        const int d = w->d[s], st = w->pair[s] == 2 ? 1 : 2;
        for (int i = 0; i < w->layers[s]; ++i, ++idx) {
            lk->d[idx]      = d;
            lk->stride[idx] = st;
            lk->l_fw1[idx]  = rand_arr((size_t) lk->film_rank * 256, 0.08, 0.0);
            lk->l_fb1[idx]  = rand_arr((size_t) lk->film_rank, 0.05, 0.0);
            lk->l_fw2[idx]  = rand_arr((size_t) 2 * d * lk->film_rank, 0.05, 0.0);
            lk->l_fb2[idx]  = rand_arr((size_t) 2 * d, 0.04, 0.0);
            lk->l_afw[idx]  = rand_arr((size_t) 2 * lk->adapter_rank * 256, 0.05, 0.0);
            lk->l_afb[idx]  = rand_arr((size_t) 2 * lk->adapter_rank, 0.04, 0.0);
            lk->l_nw[idx]   = rand_arr((size_t) d, 0.15, 1.0);
            lk->l_nb[idx]   = rand_arr((size_t) d, 0.05, 0.0);
            lk->l_dw[idx]   = rand_arr((size_t) lk->adapter_rank * d, 0.08 / sqrt(d), 0.0);
            lk->l_db[idx]   = rand_arr((size_t) lk->adapter_rank, 0.04, 0.0);
            lk->l_adw[idx]  = rand_arr((size_t) 2 * lk->adapter_rank * 4, 0.06, 0.0);
            lk->l_adb[idx]  = rand_arr((size_t) 2 * lk->adapter_rank, 0.04, 0.0);
            lk->l_uw[idx]   = rand_arr((size_t) d * lk->adapter_rank, 0.08 / sqrt(lk->adapter_rank), 0.0);
            lk->l_ub[idx]   = rand_arr((size_t) d, 0.03, 0.0);
            lk->l_sw[idx]   = rand_arr((size_t) 2 * d * 4, 0.05, 0.0);
            lk->l_sb[idx]   = rand_arr((size_t) 2 * d, 0.04, 0.0);
        }
    }
    lk->n_layers = idx;
    const int W = lk->W, H = lk->late_hidden, Po = lk->owner_proj_dim, Rf = lk->film_rank;
    lk->lf_fw1 = rand_arr((size_t) Rf * 256, 0.08, 0.0);
    lk->lf_fb1 = rand_arr((size_t) Rf, 0.05, 0.0);
    lk->lf_fw2 = rand_arr((size_t) 2 * W * Rf, 0.05, 0.0);
    lk->lf_fb2 = rand_arr((size_t) 2 * W, 0.04, 0.0);
    lk->lf_opw = rand_arr((size_t) Po * 256, 0.08, 0.0);
    lk->lf_opb = rand_arr((size_t) Po, 0.04, 0.0);
    lk->lf_wo  = rand_arr((size_t) H * Po, 0.08 / sqrt(Po), 0.0);
    lk->lf_nw  = rand_arr((size_t) W, 0.15, 1.0);
    lk->lf_nb  = rand_arr((size_t) W, 0.05, 0.0);
    lk->lf_wy  = rand_arr((size_t) H * W, 0.08 / sqrt(W), 0.0);
    lk->lf_wf  = rand_arr((size_t) H * 4, 0.06, 0.0);
    lk->lf_mb  = rand_arr((size_t) H, 0.04, 0.0);
    lk->lf_ow  = rand_arr((size_t) W * H, 0.08 / sqrt(H), 0.0);
    lk->lf_ob  = rand_arr((size_t) W, 0.03, 0.0);
    lk->lf_sw  = rand_arr((size_t) 2 * W * 4, 0.05, 0.0);
    lk->lf_sb  = rand_arr((size_t) 2 * W, 0.04, 0.0);
    return lk;
}

static void free_synth_lock(synth_lock * lk) {
    if (!lk) return;
    for (int i = 0; i < lk->n_layers; ++i) {
        free(lk->l_fw1[i]); free(lk->l_fb1[i]); free(lk->l_fw2[i]); free(lk->l_fb2[i]);
        free(lk->l_afw[i]); free(lk->l_afb[i]); free(lk->l_nw[i]);  free(lk->l_nb[i]);
        free(lk->l_dw[i]);  free(lk->l_db[i]);  free(lk->l_adw[i]); free(lk->l_adb[i]);
        free(lk->l_uw[i]);  free(lk->l_ub[i]);  free(lk->l_sw[i]);  free(lk->l_sb[i]);
    }
    free(lk->lf_fw1); free(lk->lf_fb1); free(lk->lf_fw2); free(lk->lf_fb2);
    free(lk->lf_opw); free(lk->lf_opb); free(lk->lf_wo);  free(lk->lf_nw);
    free(lk->lf_nb);  free(lk->lf_wy);  free(lk->lf_wf);  free(lk->lf_mb);
    free(lk->lf_ow);  free(lk->lf_ob);  free(lk->lf_sw);  free(lk->lf_sb);
    free(lk);
}

static void put_pad64(bytes * b) {
    static const uint8_t z[64] = { 0 };
    const size_t rem = b->n & 63u;
    if (rem) put(b, z, 64u - rem);
}

static void put_vec32(bytes * b, const double * v, size_t n) {
    for (size_t i = 0; i < n; ++i) {
        const float f = (float) v[i];
        put(b, &f, 4);
    }
    put_pad64(b);
}

static void put_fddt_mat(bytes * b, const double * v, size_t n, int is_f16) {
    for (size_t i = 0; i < n; ++i) {
        if (is_f16) {
            const uint16_t h = ore_f32_to_f16((float) v[i]);
            put(b, &h, 2);
        } else {
            const float f = (float) v[i];
            put(b, &f, 4);
        }
    }
    put_pad64(b);
}

static void put_lock_mat(bytes * b, const double * v, int rows, int cols, uint32_t fmt) {
    const size_t n = (size_t) rows * (size_t) cols;
    if (fmt == ORE_EAR_LOCK_F32) {
        put_vec32(b, v, n);
    } else if (fmt == ORE_EAR_LOCK_F16) {
        put_fddt_mat(b, v, n, 1);
    } else if (fmt == ORE_EAR_LOCK_Q8_0) {
        const int nb = cols / 32;
        for (int r = 0; r < rows; ++r) {
            for (int blk = 0; blk < nb; ++blk) {
                const double * p = v + (size_t) r * cols + (size_t) blk * 32;
                double amax = 0.0;
                for (int i = 0; i < 32; ++i) amax = fmax(amax, fabs(p[i]));
                const uint16_t dh = ore_f32_to_f16((float) (amax / 127.0));
                const double   d  = (double) ore_f16_to_f32(dh);
                uint8_t out[34];
                memcpy(out, &dh, 2);
                for (int i = 0; i < 32; ++i) {
                    int q = d > 0.0 ? (int) llround(p[i] / d) : 0;
                    if (q < -127) q = -127;
                    if (q > 127) q = 127;
                    out[2 + i] = (uint8_t) (int8_t) q;
                }
                put(b, out, 34);
            }
        }
        put_pad64(b);
    } else {
        const int nb = cols / 32;
        for (int r = 0; r < rows; ++r) {
            for (int blk = 0; blk < nb; ++blk) {
                const double * p = v + (size_t) r * cols + (size_t) blk * 32;
                double amax = 0.0;
                for (int i = 0; i < 32; ++i) amax = fmax(amax, fabs(p[i]));
                const uint16_t dh = ore_f32_to_f16((float) (amax / 7.0));
                const double   d  = (double) ore_f16_to_f32(dh);
                uint8_t out[18];
                memcpy(out, &dh, 2);
                for (int i = 0; i < 16; ++i) {
                    int q0 = d > 0.0 ? (int) llround(p[i] / d) : 0;
                    int q1 = d > 0.0 ? (int) llround(p[i + 16] / d) : 0;
                    if (q0 < -7) q0 = -7;
                    if (q0 > 7) q0 = 7;
                    if (q1 < -7) q1 = -7;
                    if (q1 > 7) q1 = 7;
                    out[2 + i] = (uint8_t) (((q0 + 8) & 15) | (((q1 + 8) & 15) << 4));
                }
                put(b, out, 18);
            }
        }
        put_pad64(b);
    }
}

static bytes serialize_synth_lock(const synth_lock * lk, const uint8_t sha256[32], uint32_t dtype) {
    const uint32_t own_fmt = dtype;
    const uint32_t frm_fmt = dtype == ORE_EAR_LOCK_Q4_Q8 ? ORE_EAR_LOCK_Q8_0 : dtype;
    const int      f16_f   = dtype != ORE_EAR_LOCK_F32;

    bytes    ob = { NULL, 0, 0 }, fb = { NULL, 0, 0 };
    uint64_t o_off[EAR_MAX_LAYERS], f_off[EAR_MAX_LAYERS];
    for (int k = 0; k < lk->n_layers; ++k) {
        const int d = lk->d[k];
        o_off[k]    = ob.n;
        put_lock_mat(&ob, lk->l_fw1[k], lk->film_rank, 256, own_fmt);
        put_vec32(&ob, lk->l_fb1[k], (size_t) lk->film_rank);
        put_lock_mat(&ob, lk->l_fw2[k], 2 * d, lk->film_rank, own_fmt);
        put_vec32(&ob, lk->l_fb2[k], (size_t) 2 * d);
        put_lock_mat(&ob, lk->l_afw[k], 2 * lk->adapter_rank, 256, own_fmt);
        put_vec32(&ob, lk->l_afb[k], (size_t) 2 * lk->adapter_rank);
    }
    const uint64_t late_o_off = ob.n;
    put_lock_mat(&ob, lk->lf_fw1, lk->film_rank, 256, own_fmt);
    put_vec32(&ob, lk->lf_fb1, (size_t) lk->film_rank);
    put_lock_mat(&ob, lk->lf_fw2, 2 * lk->W, lk->film_rank, own_fmt);
    put_vec32(&ob, lk->lf_fb2, (size_t) 2 * lk->W);
    put_lock_mat(&ob, lk->lf_opw, lk->owner_proj_dim, 256, own_fmt);
    put_vec32(&ob, lk->lf_opb, (size_t) lk->owner_proj_dim);
    put_lock_mat(&ob, lk->lf_wo, lk->late_hidden, lk->owner_proj_dim, own_fmt);
    const uint64_t owner_bytes = ob.n;

    for (int k = 0; k < lk->n_layers; ++k) {
        const int d = lk->d[k];
        f_off[k]    = owner_bytes + fb.n;
        put_vec32(&fb, lk->l_nw[k], (size_t) d);
        put_vec32(&fb, lk->l_nb[k], (size_t) d);
        put_lock_mat(&fb, lk->l_dw[k], lk->adapter_rank, d, frm_fmt);
        put_vec32(&fb, lk->l_db[k], (size_t) lk->adapter_rank);
        put_fddt_mat(&fb, lk->l_adw[k], (size_t) 2 * lk->adapter_rank * 4, f16_f);
        put_vec32(&fb, lk->l_adb[k], (size_t) 2 * lk->adapter_rank);
        put_lock_mat(&fb, lk->l_uw[k], d, lk->adapter_rank, frm_fmt);
        put_vec32(&fb, lk->l_ub[k], (size_t) d);
        put_fddt_mat(&fb, lk->l_sw[k], (size_t) 2 * d * 4, f16_f);
        put_vec32(&fb, lk->l_sb[k], (size_t) 2 * d);
    }
    const uint64_t late_f_off = owner_bytes + fb.n;
    put_vec32(&fb, lk->lf_nw, (size_t) lk->W);
    put_vec32(&fb, lk->lf_nb, (size_t) lk->W);
    put_lock_mat(&fb, lk->lf_wy, lk->late_hidden, lk->W, frm_fmt);
    put_fddt_mat(&fb, lk->lf_wf, (size_t) lk->late_hidden * 4, f16_f);
    put_vec32(&fb, lk->lf_mb, (size_t) lk->late_hidden);
    put_lock_mat(&fb, lk->lf_ow, lk->W, lk->late_hidden, frm_fmt);
    put_vec32(&fb, lk->lf_ob, (size_t) lk->W);
    put_fddt_mat(&fb, lk->lf_sw, (size_t) 2 * lk->W * 4, f16_f);
    put_vec32(&fb, lk->lf_sb, (size_t) 2 * lk->W);
    const uint64_t frame_bytes = fb.n;

    bytes data = { NULL, 0, 0 };
    put(&data, ob.p, ob.n);
    put(&data, fb.p, fb.n);
    free(ob.p);
    free(fb.p);
    const uint32_t dcrc = earlk_crc32(data.p, data.n);

    bytes out = { NULL, 0, 0 };
    put(&out, "OREARLK1", 8);
    put32(&out, 1);
    put32(&out, ORE_EAR_LOCK_FLAG_CRC32);
    put32(&out, dtype);
    put32(&out, (uint32_t) lk->n_layers);
    put32(&out, (uint32_t) lk->W);
    put32(&out, 256);
    put32(&out, 4);
    put32(&out, (uint32_t) lk->film_rank);
    put32(&out, (uint32_t) lk->adapter_rank);
    put32(&out, (uint32_t) lk->owner_proj_dim);
    put32(&out, (uint32_t) lk->late_hidden);
    put32(&out, 2);
    put32(&out, dcrc);
    put32(&out, 0);  // header_crc32 patched below
    put(&out, sha256, 32);
    put64(&out, late_o_off);
    put64(&out, late_f_off);
    put64(&out, owner_bytes);
    put64(&out, frame_bytes);
    for (int k = 0; k < lk->n_layers; ++k) {
        put32(&out, (uint32_t) k);
        put32(&out, (uint32_t) lk->d[k]);
        put32(&out, (uint32_t) lk->stride[k]);
        put32(&out, 0);
        put64(&out, o_off[k]);
        put64(&out, f_off[k]);
    }
    put_pad64(&out);
    uint32_t hcrc = earlk_crc32_update(0xffffffffu, out.p, 60);
    hcrc          = earlk_crc32_update(hcrc, out.p + 64, out.n - 64) ^ 0xffffffffu;
    memcpy(out.p + 60, &hcrc, 4);
    put(&out, data.p, data.n);
    free(data.p);
    return out;
}

// Double-precision reference of lesson/lock_math.py's before_layer and at_the_end.
static void lock_before_layer_ref(const synth_lock * lk, int k, double * x, int T, const double * emb,
                                  const float * fddt, int fddt_T) {
    const int d = lk->d[k], Rf = lk->film_rank, Ra = lk->adapter_rank, st = lk->stride[k];
    double *  h = room((size_t) Rf), * a = room((size_t) 2 * d);
    for (int r = 0; r < Rf; ++r) {
        double s = lk->l_fb1[k][r];
        for (int c = 0; c < 256; ++c) s += lk->l_fw1[k][r * 256 + c] * emb[c];
        h[r] = s / (1.0 + exp(-s));
    }
    for (int r = 0; r < 2 * d; ++r) {
        double s = lk->l_fb2[k][r];
        for (int c = 0; c < Rf; ++c) s += lk->l_fw2[k][r * Rf + c] * h[c];
        a[r] = s;
    }
    double * q0 = room((size_t) 2 * Ra);
    for (int r = 0; r < 2 * Ra; ++r) {
        double s = lk->l_afb[k][r];
        for (int c = 0; c < 256; ++c) s += lk->l_afw[k][r * 256 + c] * emb[c];
        q0[r] = s;
    }
    double * xn = room((size_t) d), * z = room((size_t) Ra), * up = room((size_t) d);
    for (int t = 0; t < T; ++t) {
        double * xt = x + (size_t) t * d;
        double   mu = 0.0, var = 0.0;
        for (int i = 0; i < d; ++i) mu += xt[i];
        mu /= d;
        for (int i = 0; i < d; ++i) var += (xt[i] - mu) * (xt[i] - mu);
        const double inv = 1.0 / sqrt(var / d + 1e-5);
        for (int i = 0; i < d; ++i) xn[i] = (xt[i] - mu) * inv * lk->l_nw[k][i] + lk->l_nb[k][i];
        const float * f = NULL;
        if (fddt && fddt_T > 0) {
            int u = t / st;
            if (u >= fddt_T) u = fddt_T - 1;
            f = fddt + (size_t) u * 4;
        }
        for (int r = 0; r < Ra; ++r) {
            double s = lk->l_db[k][r];
            for (int c = 0; c < d; ++c) s += lk->l_dw[k][r * d + c] * xn[c];
            double qg = q0[r], qb = q0[Ra + r];
            if (f) {
                qg += lk->l_adb[k][r];
                qb += lk->l_adb[k][Ra + r];
                for (int j = 0; j < 4; ++j) {
                    qg += lk->l_adw[k][r * 4 + j] * f[j];
                    qb += lk->l_adw[k][(Ra + r) * 4 + j] * f[j];
                }
            }
            const double zv = s * (1.0 + tanh(qg)) + qb;
            z[r]            = zv / (1.0 + exp(-zv));
        }
        for (int i = 0; i < d; ++i) {
            double s = lk->l_ub[k][i];
            for (int r = 0; r < Ra; ++r) s += lk->l_uw[k][i * Ra + r] * z[r];
            up[i] = s;
        }
        for (int i = 0; i < d; ++i) {
            double g = tanh(a[i]), b = a[d + i];
            if (f) {
                double fg = lk->l_sb[k][i], fb = lk->l_sb[k][d + i];
                for (int j = 0; j < 4; ++j) {
                    fg += lk->l_sw[k][i * 4 + j] * f[j];
                    fb += lk->l_sw[k][(d + i) * 4 + j] * f[j];
                }
                g += tanh(fg);
                b += fb;
            }
            xt[i] = xt[i] * (1.0 + g) + b + up[i];
        }
    }
    free(h); free(a); free(q0); free(xn); free(z); free(up);
}

static void lock_late_ref(const synth_lock * lk, double * x, int T, const double * emb, const float * fddt,
                          int fddt_T) {
    const int W = lk->W, Rf = lk->film_rank, Po = lk->owner_proj_dim, H = lk->late_hidden;
    double *  fh = room((size_t) Rf), * a = room((size_t) 2 * W), * op = room((size_t) Po);
    for (int r = 0; r < Rf; ++r) {
        double s = lk->lf_fb1[r];
        for (int c = 0; c < 256; ++c) s += lk->lf_fw1[r * 256 + c] * emb[c];
        fh[r] = s / (1.0 + exp(-s));
    }
    for (int r = 0; r < 2 * W; ++r) {
        double s = lk->lf_fb2[r];
        for (int c = 0; c < Rf; ++c) s += lk->lf_fw2[r * Rf + c] * fh[c];
        a[r] = s;
    }
    for (int r = 0; r < Po; ++r) {
        double s = lk->lf_opb[r];
        for (int c = 0; c < 256; ++c) s += lk->lf_opw[r * 256 + c] * emb[c];
        op[r] = s;
    }
    double * xn = room((size_t) W), * z = room((size_t) H), * up = room((size_t) W);
    for (int t = 0; t < T; ++t) {
        double * xt = x + (size_t) t * W;
        double   mu = 0.0, var = 0.0;
        for (int i = 0; i < W; ++i) mu += xt[i];
        mu /= W;
        for (int i = 0; i < W; ++i) var += (xt[i] - mu) * (xt[i] - mu);
        const double inv = 1.0 / sqrt(var / W + 1e-5);
        for (int i = 0; i < W; ++i) xn[i] = (xt[i] - mu) * inv * lk->lf_nw[i] + lk->lf_nb[i];
        const float * f = NULL;
        if (fddt && fddt_T > 0) {
            int u = t / 2;
            if (u >= fddt_T) u = fddt_T - 1;
            f = fddt + (size_t) u * 4;
        }
        for (int r = 0; r < H; ++r) {
            double s = lk->lf_mb[r];
            for (int c = 0; c < W; ++c) s += lk->lf_wy[r * W + c] * xn[c];
            for (int c = 0; c < Po; ++c) s += lk->lf_wo[r * Po + c] * op[c];
            if (f) {
                for (int j = 0; j < 4; ++j) s += lk->lf_wf[r * 4 + j] * f[j];
            }
            z[r] = s / (1.0 + exp(-s));
        }
        for (int i = 0; i < W; ++i) {
            double s = lk->lf_ob[i];
            for (int r = 0; r < H; ++r) s += lk->lf_ow[i * H + r] * z[r];
            up[i] = s;
        }
        for (int i = 0; i < W; ++i) {
            double g = tanh(a[i]), b = a[W + i];
            if (f) {
                double fg = lk->lf_sb[i], fb = lk->lf_sb[W + i];
                for (int j = 0; j < 4; ++j) {
                    fg += lk->lf_sw[i * 4 + j] * f[j];
                    fb += lk->lf_sw[(W + i) * 4 + j] * f[j];
                }
                g += tanh(fg);
                b += fb;
            }
            xt[i] = xt[i] * (1.0 + g) + b + up[i];
        }
    }
    free(fh); free(a); free(op); free(xn); free(z); free(up);
}

// Double-precision reference of the whole encoder with optional Voice Lock.
static double * definition_locked(const network * w, const synth_lock * lk, const float * pcm, int n,
                                  const float * emb256, const float * fddt, int fddt_T, int * frames) {
    if (!lk || !emb256) return definition(w, pcm, n, frames);
    double emb[256], n2 = 0.0;
    for (int i = 0; i < 256; ++i) n2 += (double) emb256[i] * emb256[i];
    for (int i = 0; i < 256; ++i) emb[i] = (double) emb256[i] / sqrt(n2);

    const int T1 = (n - 320) / 160 + 1, T2 = (T1 + 1) / 2, T3 = (T2 + 1) / 2, W = w->width;
    const int c1 = w->c1, c2 = w->c2, c3 = w->c3, flat = 15 * c3;
    const double * win = V(w, "mel.window", 0), * bank = V(w, "mel.fb", 0);
    double * mel = room((size_t) T1 * 64);
    for (int t = 0; t < T1; ++t) {
        double power[161];
        for (int k = 0; k < 161; ++k) {
            double re = 0, im = 0;
            for (int i = 0; i < 320; ++i) {
                const double a = 2 * M_PI * k * i / 320.0, x = (double) pcm[t * 160 + i] * win[i];
                re += cos(a) * x;
                im -= sin(a) * x;
            }
            power[k] = re * re + im * im;
        }
        for (int b = 0; b < 64; ++b) {
            double s = 0;
            for (int k = 0; k < 161; ++k) s += bank[b * 161 + k] * power[k];
            mel[t * 64 + b] = log(s < 1e-9 ? 1e-9 : s > 1e9 ? 1e9 : s);
        }
    }
    double * a = turned(mel, T1, 64, 1, T1, 64, c1, 1, 2, 1, V(w, "fe.c1.w", 0), V(w, "fe.c1.b", 0));
    double * b = turned(a, T1, 64, c1, T2, 31, c2, 2, 1, 0, V(w, "fe.c2.w", 0), V(w, "fe.c2.b", 0));
    double * c = turned(b, T2, 31, c2, T3, 15, c3, 2, 1, 0, V(w, "fe.c3.w", 0), V(w, "fe.c3.b", 0));
    double * m = room((size_t) T3 * flat);
    const double * dw = V(w, "fe.cd.w", 0), * db = V(w, "fe.cd.b", 0);
    for (int t = 0; t < T3; ++t) for (int f = 0; f < 15; ++f) for (int ch = 0; ch < c3; ++ch) {
        double s = db[ch];
        for (int i = 0; i < 9; ++i) {
            const int tt = t + i / 3 - 2, ff = f + i % 3 - 1;
            if (tt >= 0 && ff >= 0 && ff < 15) s += dw[i * c3 + ch] * c[(tt * 15 + ff) * c3 + ch];
        }
        m[(t * 15 + f) * c3 + ch] = s;
    }
    double * up = lin(w, "fe.cp1", 0, c3, w->mid, m, T3 * 15, ACT_B);
    double * down = lin(w, "fe.cp2", 0, w->mid, c3, up, T3 * 15, ACT_NONE);
    grow(c, down, (size_t) T3 * flat);
    for (int t = 0; t < T3; ++t) for (int f = 0; f < 15; ++f) for (int ch = 0; ch < c3; ++ch)
        m[t * flat + ch * 15 + f] = c[t * flat + f * c3 + ch];
    double * x = lin(w, "fe.out", 0, flat, W, m, T3, ACT_NONE);
    x          = (double *) realloc(x, (size_t) (T3 + 1) * W * sizeof(double));
    memset(x + T3 * W, 0, (size_t) W * sizeof(double));
    free(mel); free(a); free(b); free(c); free(m); free(up);

    const double * lang = V(w, "lang.emb", 0);
    int            l    = 0;
    for (int s = 0; s < w->stacks; ++s) {
        const int      d = w->d[s], A = w->att * d / 2, H = w->head, T = (T3 + w->pair[s] - 1) / w->pair[s], in = W * w->pair[s];
        const double * share = V(w, "s%d.rs", s), first = V(w, "s%d.in", s)[0];
        double *       v = times(V(w, "s%d.proj", s), NULL, in, d, x, T, ACT_NONE), * sum = room((size_t) T * d);
        for (int i = 0; i < T * d; ++i) sum[i] = share[0] * v[i], v[i] *= first;
        for (int k = 0; k < w->layers[s]; ++k, ++l) {
            lock_before_layer_ref(lk, l, v, T, emb, fddt, fddt_T);
            double * r = room((size_t) T * d);
            memcpy(r, v, (size_t) T * d * sizeof(double));
            double * h = lin(w, "l%d.ff1a", l, d, w->up[s], v, T, ACT_A);
            grow(v, lin(w, "l%d.ff1b", l, w->up[s], d, h, T, ACT_NONE), (size_t) T * d);
            free(h);
            double *       q  = room((size_t) T * d);
            const double * an = V(w, "l%d.an", l);
            for (int t = 0; t < T; ++t) {
                double p = 0;
                for (int i = 0; i < d; ++i) p += r[t * d + i] * r[t * d + i];
                for (int i = 0; i < d; ++i) q[t * d + i] = r[t * d + i] / sqrt(p / d + 1e-6) * an[i];
            }
            double * qk = lin(w, "l%d.qk", l, d, 2 * A, q, T, ACT_NONE), * vg = lin(w, "l%d.vg", l, d, 3 * A, v, T, ACT_NONE);
            for (int t = 0; t < T; ++t) for (int hd = 0; hd < 2 * A / H; ++hd) for (int i = 0; i < H / 2; ++i) {
                double *     p = qk + t * 2 * A + hd * H + 2 * i, x0 = p[0], x1 = p[1];
                const double g = t * pow(10000.0, -2.0 * i / H);
                p[0]           = x0 * cos(g) - x1 * sin(g);
                p[1]           = x0 * sin(g) + x1 * cos(g);
            }
            double * o = room((size_t) T * d);
            for (int hd = 0; hd < A / H; ++hd) for (int t = 0; t < T; ++t) {
                double e[512], top = -1e300, all = 0;
                for (int u = 0; u < T; ++u) {
                    e[u] = 0;
                    for (int i = 0; i < H; ++i) e[u] += qk[t * 2 * A + hd * H + i] * qk[u * 2 * A + A + hd * H + i];
                    e[u] /= sqrt(H);
                    top = fmax(top, e[u]);
                }
                for (int u = 0; u < T; ++u) all += e[u] = exp(e[u] - top);
                for (int i = 0; i < H; ++i) {
                    double z = 0;
                    for (int u = 0; u < T; ++u) z += e[u] / all * vg[u * 3 * A + hd * H + i] * sig(vg[u * 3 * A + A + hd * H + i]);
                    o[t * A + hd * H + i] = z * sig(vg[t * 3 * A + 2 * A + hd * H + i]);
                }
            }
            grow(v, lin(w, "l%d.ao", l, A, d, o, T, ACT_NONE), (size_t) T * d);
            double *       g  = lin(w, "l%d.ca", l, d, 2 * d, v, T, ACT_NONE);
            const double * tw = V(w, "l%d.dw.w", l), * tb = V(w, "l%d.dw.b", l), * mw = V(w, "l%d.wm", l);
            for (int i = 0; i < d; ++i) {
                double mean = 0;
                for (int t = 0; t < T; ++t) mean += g[t * 2 * d + i] / T;
                for (int t = 0; t < T; ++t) {
                    double z = tb[i] + mean * mw[i];
                    for (int j = 0; j < w->taps[s]; ++j) {
                        const int u = t + j - w->taps[s] / 2;
                        if (u >= 0 && u < T) z += tw[j * d + i] * g[u * 2 * d + i];
                    }
                    o[t * d + i] = act(z * sig(g[t * 2 * d + d + i]), ACT_A);
                }
            }
            grow(v, lin(w, "l%d.cb", l, d, d, o, T, ACT_NONE), (size_t) T * d);
            h = lin(w, "l%d.ff2a", l, d, w->up[s], v, T, ACT_A);
            grow(v, lin(w, "l%d.ff2b", l, w->up[s], d, h, T, ACT_NONE), (size_t) T * d);
            const double * no = V(w, "l%d.no", l);
            for (int t = 0; t < T; ++t) {
                double p = 0;
                for (int i = 0; i < d; ++i) {
                    v[t * d + i] = r[t * d + i] + 0.25 * (v[t * d + i] - r[t * d + i]);
                    p += v[t * d + i] * v[t * d + i];
                }
                for (int i = 0; i < d; ++i) {
                    double z = v[t * d + i] / sqrt(p / d + 1e-6) * no[i];
                    if (l % 2 == 1) {
                        const double * fw = V(w, "film.%d.w", l), * fb = V(w, "film.%d.b", l);
                        double         scale = 1 + fb[i], shift = fb[d + i];
                        for (int j = 0; j < 128; ++j) scale += fw[i * 128 + j] * lang[j], shift += fw[(d + i) * 128 + j] * lang[j];
                        z = z * scale + shift;
                    }
                    v[t * d + i] = z;
                    sum[t * d + i] += share[k + 1] * z;
                }
            }
            free(r); free(h); free(q); free(qk); free(vg); free(o); free(g);
        }
        double * back = times(V(w, "s%d.back", s), NULL, d, in, sum, T, ACT_NONE);
        grow(x, back, (size_t) T3 * W);
        free(v); free(sum);
    }
    const double * norm = V(w, "out.norm", 0), * fold = V(w, "fuse.a.lang", 0);
    for (int t = 0; t < T3; ++t) {
        double p = 0;
        for (int i = 0; i < W; ++i) p += x[t * W + i] * x[t * W + i];
        for (int i = 0; i < W; ++i) x[t * W + i] *= norm[0] / sqrt(p / W + norm[1] * norm[1]);
    }
    double * u = lin(w, "fuse.a", 0, W, 2 * W, x, T3, ACT_NONE);
    for (int t = 0; t < T3; ++t) for (int i = 0; i < 2 * W; ++i) {
        for (int j = 0; j < 128; ++j) u[t * 2 * W + i] += fold[i * 128 + j] * lang[j];
        u[t * 2 * W + i] = fmax(0.0, u[t * 2 * W + i]);
    }
    grow(x, lin(w, "fuse.b", 0, 2 * W, W, u, T3, ACT_NONE), (size_t) T3 * W);
    lock_late_ref(lk, x, T3, emb, fddt, fddt_T);
    double * out = lin(w, "e2e.enc", 0, W, w->hidden, x, T3, ACT_NONE);
    free(u); free(x);
    *frames = T3;
    return out;
}

static void check_voice_lock(const char * path) {
    network * w = make_network(ORE_T_F32, 64, 0);
    size_t    header;
    bytes     file = serialize(w, &header);
    CHECK(write_file(path, file.p, file.n), "lock: cannot write model");
    const char *    err = NULL;
    ore_ear_model * m   = ore_ear_model_open(path, &err);
    CHECK(m != NULL && !ore_ear_model_has_lock(m) && ore_ear_model_lock_dtype(m) == -1, "lock: base model open");

    size_t          tlen = 0;
    const uint8_t * tbuf = ore_gguf_tensor_table(m->g, &tlen);
    uint8_t         sha[32];
    ore_speaker_sha256(tbuf, tlen, sha);

    synth_lock * slk  = make_synth_lock(w);
    const int    n    = 9000;
    float *      clip = make_clip(n);
    float        emb1[256], emb2[256], zero_emb[256] = { 0 };
    for (int i = 0; i < 256; ++i) {
        emb1[i] = rnd_f();
        emb2[i] = rnd_f();
    }
    float fddt_short[10 * 4], fddt_long[40 * 4];
    for (int i = 0; i < 40; ++i) {
        fddt_long[i * 4 + 0] = 0.4f * rnd_f();
        fddt_long[i * 4 + 1] = 0.4f * rnd_f();
        fddt_long[i * 4 + 2] = 0.5f * rnd_f();
        fddt_long[i * 4 + 3] = (i % 5 == 0) ? 0.0f : 1.0f;
        if (i < 10) memcpy(fddt_short + i * 4, fddt_long + i * 4, 16);
    }

    // 1. Baseline OFF projections (CPU + Metal) before any sidecar exists.
    ore_ear * ecpu = ore_ear_open_kernels(m, 2, NULL);
    CHECK(ore_ear_run(ecpu, clip, n) == ORE_OK, "lock: base cpu off run");
    const int    T_off = ecpu->frames;
    const size_t N_off = (size_t) T_off * (size_t) w->hidden;
    float *      off_cpu_proj = (float *) malloc(N_off * sizeof(float));
    memcpy(off_cpu_proj, ecpu->proj, N_off * sizeof(float));
    char * off_cpu_txt = (char *) malloc(strlen(ore_ear_text(ecpu)) + 1);
    strcpy(off_cpu_txt, ore_ear_text(ecpu));
#if ORE_EAR_METAL
    ore_ear * egpu = ore_ear_open(m, 2);
    float *   off_gpu_proj = NULL;
    char *    off_gpu_txt  = NULL;
    if (egpu && ore_ear_uses_gpu(egpu)) {
        CHECK(ore_ear_run(egpu, clip, n) == ORE_OK, "lock: base gpu off run");
        off_gpu_proj = (float *) malloc(N_off * sizeof(float));
        memcpy(off_gpu_proj, egpu->proj, N_off * sizeof(float));
        off_gpu_txt = (char *) malloc(strlen(ore_ear_text(egpu)) + 1);
        strcpy(off_gpu_txt, ore_ear_text(egpu));
    }
#endif

    // 2. Test all 4 dtypes against double-precision reference (short FDDT, long FDDT, FiLM-only).
    const uint32_t dtypes[4] = { ORE_EAR_LOCK_F32, ORE_EAR_LOCK_F16, ORE_EAR_LOCK_Q8_0, ORE_EAR_LOCK_Q4_Q8 };
    const double   tol_cpu[4] = { 2e-3, 3e-3, 0.08, 0.12 };
#if ORE_EAR_METAL
    const double   tol_gpu[4] = { 0.04, 0.04, 0.08, 0.12 };
#endif
    const char *   tables[]   = { "generic", "neon", "avx512", "avx512+avx2", "avx2", "sse" };

    int       T_ref = 0;
    double *  want_short = definition_locked(w, slk, clip, n, emb1, fddt_short, 10, &T_ref);
    double *  want_long  = definition_locked(w, slk, clip, n, emb1, fddt_long, 40, &T_ref);
    double *  want_film  = definition_locked(w, slk, clip, n, emb1, NULL, 0, &T_ref);

    for (int di = 0; di < 4; ++di) {
        bytes lk_file = serialize_synth_lock(slk, sha, dtypes[di]);
        CHECK(ore_ear_model_load_lock_memory(m, lk_file.p, lk_file.n, &err) == ORE_OK,
              "lock dtype %u: load_memory failed: %s", dtypes[di], err ? err : "?");
        CHECK(ore_ear_model_has_lock(m) && ore_ear_model_lock_dtype(m) == (int) dtypes[di], "lock: dtype query");

        // OFF == OFF with sidecar loaded (no owner, zero owner, cleared owner).
        CHECK(ore_ear_set_speaker_cond(ecpu, NULL, NULL, 0) == ORE_OK && ore_ear_run(ecpu, clip, n) == ORE_OK, "lock off run");
        CHECK(memcmp(ecpu->proj, off_cpu_proj, N_off * sizeof(float)) == 0 && strcmp(ore_ear_text(ecpu), off_cpu_txt) == 0,
              "lock dtype %u: CPU OFF != untaught", dtypes[di]);
        // A row may say that a step lies in the owner's part; the weights see it voiced.
        float his[10 * 4], plain[10 * 4];
        memcpy(his, fddt_short, sizeof his);
        memcpy(plain, fddt_short, sizeof plain);
        for (int t = 0; t < 10; ++t) {
            his[4 * t + 3]   = t < 3 ? 0.0f : ORE_SPEAKER_OWNER_PART;
            plain[4 * t + 3] = t < 3 ? 0.0f : 1.0f;
        }
        CHECK(ore_ear_set_speaker_cond(ecpu, emb1, his, 10) == ORE_OK, "rows of the owner's part refused");
        CHECK(!memcmp(ecpu->lock.fddt.p, plain, sizeof plain), "the owner's part reached the weights");
        CHECK(ore_ear_set_speaker_cond(ecpu, zero_emb, fddt_short, 10) == ORE_OK && ore_ear_run(ecpu, clip, n) == ORE_OK, "lock zero owner");
        CHECK(memcmp(ecpu->proj, off_cpu_proj, N_off * sizeof(float)) == 0, "lock dtype %u: zero owner != untaught", dtypes[di]);

        // All CPU kernel tables + 1 & 3 threads must give identical bits (except SSE) and match ref.
        float * first_proj = NULL;
        for (size_t kt = 0; kt < sizeof(tables) / sizeof(*tables); ++kt) {
            for (int th = 1; th <= 3; th += 2) {
                ore_ear * ek = ore_ear_open_kernels(m, th, tables[kt]);
                if (!ek) continue;
                CHECK(ore_ear_set_speaker_cond(ek, emb1, fddt_short, 10) == ORE_OK, "set_speaker_cond short");
                CHECK(ore_ear_run(ek, clip, n) == ORE_OK, "lock %u %s run", dtypes[di], tables[kt]);
                const double off = distance(ek->proj, want_short, N_off);
                CHECK(off < tol_cpu[di], "lock dtype %u %s: %.5f from ref (tol %.4f)", dtypes[di], tables[kt], off, tol_cpu[di]);
                CHECK(memcmp(ek->proj, off_cpu_proj, N_off * sizeof(float)) != 0, "lock dtype %u: had no effect", dtypes[di]);
                if (!first_proj) {
                    first_proj = (float *) malloc(N_off * sizeof(float));
                    memcpy(first_proj, ek->proj, N_off * sizeof(float));
                } else if (strcmp(tables[kt], "sse") != 0) {
                    CHECK(memcmp(first_proj, ek->proj, N_off * sizeof(float)) == 0,
                          "lock dtype %u: %s (%d th) differs from generic", dtypes[di], tables[kt], th);
                }
                if (kt == 0 && th == 1) {
                    // Long FDDT and FiLM-only (T=0) checks.
                    CHECK(ore_ear_set_speaker_cond(ek, emb1, fddt_long, 40) == ORE_OK && ore_ear_run(ek, clip, n) == ORE_OK, "long fddt");
                    CHECK(distance(ek->proj, want_long, N_off) < tol_cpu[di], "lock dtype %u long fddt diff", dtypes[di]);
                    CHECK(ore_ear_set_speaker_cond(ek, emb1, NULL, 0) == ORE_OK && ore_ear_run(ek, clip, n) == ORE_OK, "film only");
                    CHECK(distance(ek->proj, want_film, N_off) < tol_cpu[di], "lock dtype %u film-only diff", dtypes[di]);
                    // Owner switch changes output; switching back restores exact bits.
                    CHECK(ore_ear_set_speaker_cond(ek, emb2, fddt_short, 10) == ORE_OK && ore_ear_run(ek, clip, n) == ORE_OK, "emb2");
                    CHECK(memcmp(first_proj, ek->proj, N_off * sizeof(float)) != 0, "lock dtype %u: emb2 identical to emb1", dtypes[di]);
                    CHECK(ore_ear_set_speaker_cond(ek, emb1, fddt_short, 10) == ORE_OK && ore_ear_run(ek, clip, n) == ORE_OK, "emb1 back");
                    CHECK(memcmp(first_proj, ek->proj, N_off * sizeof(float)) == 0, "lock dtype %u: emb1 not restored", dtypes[di]);
                    // Zero allocation on repeat reading after the first!
                    real_allocs = 0;
                    CHECK(ore_ear_set_speaker_cond(ek, emb1, fddt_short, 10) == ORE_OK && ore_ear_run(ek, clip, n) == ORE_OK, "repeat");
                    CHECK(real_allocs == 0, "lock dtype %u: repeat reading allocated %ld times", dtypes[di], real_allocs);
                }
                ore_ear_close(ek);
            }
        }
        free(first_proj);

#if ORE_EAR_METAL
        if (egpu && ore_ear_uses_gpu(egpu)) {
            CHECK(ore_ear_set_speaker_cond(egpu, NULL, NULL, 0) == ORE_OK && ore_ear_run(egpu, clip, n) == ORE_OK, "gpu off");
            CHECK(memcmp(egpu->proj, off_gpu_proj, N_off * sizeof(float)) == 0 && strcmp(ore_ear_text(egpu), off_gpu_txt) == 0,
                  "lock dtype %u: GPU OFF != untaught", dtypes[di]);
            CHECK(ore_ear_set_speaker_cond(egpu, emb1, fddt_short, 10) == ORE_OK && ore_ear_run(egpu, clip, n) == ORE_OK, "gpu on short");
            const double off_g = distance(egpu->proj, want_short, N_off);
            CHECK(off_g < tol_gpu[di], "lock dtype %u Metal short: %.5f from ref", dtypes[di], off_g);
            float * once = (float *) malloc(N_off * sizeof(float));
            memcpy(once, egpu->proj, N_off * sizeof(float));
            real_allocs = 0;
            CHECK(ore_ear_set_speaker_cond(egpu, emb1, fddt_short, 10) == ORE_OK && ore_ear_run(egpu, clip, n) == ORE_OK, "gpu repeat");
            CHECK(memcmp(once, egpu->proj, N_off * sizeof(float)) == 0, "lock dtype %u Metal repeat differs", dtypes[di]);
            CHECK(real_allocs == 0, "lock dtype %u Metal repeat allocated %ld times", dtypes[di], real_allocs);
            ore_ear_trim(egpu);
            CHECK(ore_ear_run(egpu, clip, n) == ORE_OK && memcmp(once, egpu->proj, N_off * sizeof(float)) == 0,
                  "lock dtype %u Metal after trim differs", dtypes[di]);
            free(once);
            CHECK(ore_ear_set_speaker_cond(egpu, emb1, NULL, 0) == ORE_OK && ore_ear_run(egpu, clip, n) == ORE_OK, "gpu film only");
            CHECK(distance(egpu->proj, want_film, N_off) < tol_gpu[di], "lock dtype %u Metal film-only diff", dtypes[di]);
        }
#endif
        free(lk_file.p);
    }

    // Detach lock -> OFF == OFF.
    CHECK(ore_ear_model_load_lock(m, NULL, &err) == ORE_OK && !ore_ear_model_has_lock(m), "lock detach");
    CHECK(ore_ear_set_speaker_cond(ecpu, emb1, fddt_short, 10) == ORE_OK && ore_ear_run(ecpu, clip, n) == ORE_OK, "after detach");
    CHECK(memcmp(ecpu->proj, off_cpu_proj, N_off * sizeof(float)) == 0, "detached lock still changed output");

    // 3. Sidecar auto-discovery (<stem>.orearlk) + corrupt/wrong-model rejection.
    char side_path[512];
    const size_t plen = strlen(path);
    if (plen > 5 && strcmp(path + plen - 5, ".gguf") == 0) {
        snprintf(side_path, sizeof(side_path), "%.*s.orearlk", (int) (plen - 5), path);
    } else {
        snprintf(side_path, sizeof(side_path), "%s.orearlk", path);
    }
    bytes good = serialize_synth_lock(slk, sha, ORE_EAR_LOCK_Q8_0);
    CHECK(write_file(side_path, good.p, good.n), "write sidecar");
    ore_ear_model * m2 = ore_ear_model_open(path, &err);
    CHECK(m2 != NULL && ore_ear_model_has_lock(m2) && ore_ear_model_lock_dtype(m2) == ORE_EAR_LOCK_Q8_0,
          "auto-discover sidecar failed: %s", err ? err : "?");
    ore_ear_model_close(m2);

    // Wrong model SHA-256 -> refused both on explicit load and auto-discovery!
    uint8_t wrong_sha[32];
    memcpy(wrong_sha, sha, 32);
    wrong_sha[0] ^= 0xffu;
    bytes wrong_m = serialize_synth_lock(slk, wrong_sha, ORE_EAR_LOCK_Q8_0);
    err = NULL;
    CHECK(ore_ear_model_load_lock_memory(m, wrong_m.p, wrong_m.n, &err) == ORE_ERR_INVALID && err != NULL,
          "wrong-model sidecar accepted");
    write_file(side_path, wrong_m.p, wrong_m.n);
    err = NULL;
    CHECK(ore_ear_model_open(path, &err) == NULL && err != NULL, "wrong-model sidecar beside model opened");
    free(wrong_m.p);

    // Broken sidecars: truncated, bad magic, flipped header bit, flipped data bit, non-finite bias.
    CHECK(ore_ear_model_load_lock_memory(m, good.p, 32, &err) == ORE_ERR_INVALID && err != NULL, "short sidecar accepted");
    CHECK(ore_ear_model_load_lock_memory(m, good.p, good.n - 64, &err) == ORE_ERR_INVALID && err != NULL, "trunc accepted");
    bytes bad = { (uint8_t *) malloc(good.n), good.n, good.n };
    memcpy(bad.p, good.p, good.n); bad.p[0] ^= 1;
    CHECK(ore_ear_model_load_lock_memory(m, bad.p, bad.n, &err) == ORE_ERR_INVALID && err != NULL, "bad magic accepted");
    memcpy(bad.p, good.p, good.n); bad.p[20] ^= 1;  // header bit -> header CRC fail
    CHECK(ore_ear_model_load_lock_memory(m, bad.p, bad.n, &err) == ORE_ERR_INVALID && err != NULL, "header bit flip accepted");
    memcpy(bad.p, good.p, good.n); bad.p[good.n - 17] ^= 1;  // data bit -> data CRC fail
    CHECK(ore_ear_model_load_lock_memory(m, bad.p, bad.n, &err) == ORE_ERR_INVALID && err != NULL, "data bit flip accepted");
    write_file(side_path, bad.p, bad.n);
    err = NULL;
    CHECK(ore_ear_model_open(path, &err) == NULL && err != NULL, "corrupt sidecar beside model opened");
    remove(side_path);
    free(bad.p);

    // Invalid speaker_cond arguments must be rejected cleanly.
    float nan_emb[256]; memcpy(nan_emb, emb1, sizeof(nan_emb)); nan_emb[7] = NAN;
    float nan_f[4] = { 0.1f, NAN, 0.0f, 1.0f };
    CHECK(ore_ear_set_speaker_cond(NULL, emb1, fddt_short, 10) == ORE_ERR_INVALID, "NULL ear accepted");
    CHECK(ore_ear_set_speaker_cond(ecpu, emb1, fddt_short, -1) == ORE_ERR_INVALID, "neg T accepted");
    CHECK(ore_ear_set_speaker_cond(ecpu, emb1, NULL, 5) == ORE_ERR_INVALID, "NULL fddt with T>0 accepted");
    CHECK(ore_ear_set_speaker_cond(ecpu, nan_emb, fddt_short, 10) == ORE_ERR_INVALID, "NaN emb accepted");
    CHECK(ore_ear_set_speaker_cond(ecpu, emb1, nan_f, 1) == ORE_ERR_INVALID, "NaN fddt accepted");

    // 4. OOM injection while Voice Lock is active.
    CHECK(ore_ear_model_load_lock_memory(m, good.p, good.n, &err) == ORE_OK, "reload good for oom");
    for (refuse_at = 0;; ++refuse_at) {
        asked       = 0;
        ore_ear * e = ore_ear_open_kernels(m, 2, NULL);
        if (!e) continue;
        ore_status st = ore_ear_set_speaker_cond(e, emb1, fddt_short, 10);
        if (st == ORE_OK) st = ore_ear_run(e, clip, n);
        if (st == ORE_OK) {
            ore_ear_close(e);
            break;
        }
        CHECK(st == ORE_ERR_MEMORY && !*ore_ear_text(e) && ore_ear_word_count(e) == 0,
              "lock oom %ld: st=%d words=%d", refuse_at, st, ore_ear_word_count(e));
        ore_ear_close(e);
    }
    refuse_at = -1;

    free(good.p);
    free(want_short); free(want_long); free(want_film);
    free(off_cpu_proj); free(off_cpu_txt);
#if ORE_EAR_METAL
    free(off_gpu_proj); free(off_gpu_txt);
    ore_ear_close(egpu);
#endif
    ore_ear_close(ecpu);
    ore_ear_model_close(m);
    free(clip);
    free_synth_lock(slk);
    free(file.p);
    free_network(w);
}

// Fixed decisions exercise the real text, timing and alignment paths without
// having to make a particular sentence come out of the random network.
static void check_spelling(ore_ear * e, const int * ids, int count, int alt_step, int alt_id,
                           float gap, const char * expected, const char * first) {
    float logits[32];
    e->text_len = e->word_chars_len = 0;
    e->words_len = 0;
    if (e->text) e->text[0] = 0;
    if (e->vocabulary) CHECK(ore_ear_steps_begin(e, count), "words: no trace");
    for (int j = 0; j < count; ++j) {
        const int id = ids[j];
        for (int k = 0; k < 32; ++k) logits[k] = -50;
        logits[id] = 0;
        if (j == alt_step) logits[alt_id] = -gap;
        if (e->vocabulary) ore_ear_save_step(e, id, logits);
        if (id == e->m->n_pieces) continue;
        CHECK(text_piece(e, id) && record_word_piece(e, id, j, .6f), "words: no piece");
    }
    if (e->vocabulary) CHECK(apply_vocabulary(e), "words: matching failed");
    CHECK(!strcmp(ore_ear_text(e), expected), "words: unexpected spelling");
    ore_ear_word it;
    CHECK(ore_ear_word_at(e, 0, &it) && !strcmp(it.text, first) && it.certainty == .6f &&
              e->words[0].first_frame == 0, "words: word and text out of step");
}

static void check_vocabulary(void) {
    const char * pieces[] = {"▁","Вер","и","е","щагин","ым","а",",","фиг","ма","Клод",".",
                             "вы","движение","прощанием","у","Кл","од","ом","Ф","иг","м"};
    enum { N = sizeof(pieces) / sizeof(pieces[0]) };
    uint32_t length[N], kind[N];
    for (int i = 0; i < N; ++i) {
        length[i] = (uint32_t) strlen(pieces[i]);
        kind[i] = 1;
    }
    ore_ear_model m = {0};
    m.n_pieces = N;
    m.per_frame = 3;
    m.piece = pieces;
    m.piece_len = length;
    m.piece_kind = kind;
    ore_ear * e = ore_ear_open_kernels(&m, 1, NULL);
    CHECK(e != NULL, "words: open");
    if (!e) return;
    char name[] = "Верещагин";
    ore_vocab_entry taught[] = {{name, ORE_VOCAB_TIER_USER, 0}, {"Figma", ORE_VOCAB_TIER_USER, 0},
                                 {"Claude", ORE_VOCAB_TIER_USER, 0}, {"движение", ORE_VOCAB_TIER_USER, 0},
                                 {"прощание", ORE_VOCAB_TIER_USER, 0}, {NULL, ORE_VOCAB_TIER_USER, 0}};
    const int personal[] = {0, 1, N, 2, 4, 5, 7};
    const int other_case[] = {0, 15, 0, 1, 2, 4, 6};
    const int brands[] = {0, 8, 9, 7, 0, 10, 11};
    const int oblique[] = {0, 19, 20, 21, 3, 0, 16, 17, 18};
    const int unchanged[] = {0, 12, 13, 0, 14};
    CHECK(ore_ear_set_vocabulary_weighted(NULL, taught, 6) == ORE_ERR_INVALID, "words: null session");
    check_spelling(e, personal, 7, 3, 3, 1, "Верищагиным,", "Верищагиным,");
    CHECK(ore_ear_set_vocabulary_weighted(e, taught, 6) == ORE_OK, "words: install");
    name[0] = 0;  // the copies survive the caller
    check_spelling(e, personal, 7, 3, 3, 1, "Верещагиным,", "Верещагиным,");
    check_spelling(e, other_case, 7, 4, 3, 1, "у Верещагина", "у");
    check_spelling(e, personal, 7, 3, 3, 20, "Верищагиным,", "Верищагиным,");
    check_spelling(e, brands, 7, -1, 0, 0, "Figma, Claude.", "Figma,");
    check_spelling(e, oblique, 9, -1, 0, 0, "Figma Claude", "Figma");
    check_spelling(e, unchanged, 5, 1, N, .1f, "выдвижение прощанием", "выдвижение");
    ore_ear_trim(e);
    CHECK(!e->steps, "words: trim held scores");
    check_spelling(e, brands, 7, -1, 0, 0, "Figma, Claude.", "Figma,");
    ore_vocab_entry replacement = {"Верещагин", ORE_VOCAB_TIER_CONTEXT, 0};
    // Refuse each allocation in a swap. The old list still works.
    for (long at = 0;; ++at) {
        asked = 0;
        refuse_at = at;
        const ore_status status = ore_ear_set_vocabulary_weighted(e, &replacement, 1);
        refuse_at = -1;
        if (status == ORE_OK) break;
        CHECK(status == ORE_ERR_MEMORY, "words: unexpected swap failure");
        check_spelling(e, brands, 7, -1, 0, 0, "Figma, Claude.", "Figma,");
    }
    check_spelling(e, personal, 7, 3, 3, 6, "Верищагиным,", "Верищагиным,");
    replacement.weight = 1.5f;
    CHECK(ore_ear_set_vocabulary_weighted(e, &replacement, 1) == ORE_OK, "words: override");
    check_spelling(e, personal, 7, 3, 3, 6, "Верещагиным,", "Верещагиным,");
    CHECK(ore_ear_set_vocabulary_weighted(e, NULL, 1) == ORE_OK && !e->steps, "words: clear");
    check_spelling(e, personal, 7, 3, 3, 1, "Верищагиным,", "Верищагиным,");
    CHECK(ore_ear_set_vocabulary_weighted(e, taught, 0) == ORE_OK, "words: zero");
    ore_ear_close(e);
}

int main(int argc, char ** argv) {
    const char * path = argc > 1 ? argv[1] : "ear_selftest.gguf";
    check_vocabulary();
    check_network(path, ORE_T_F16, 64, 0, "half precision");
    check_network(path, ORE_T_F16, 64, 1, "other sizes");
    check_network(path, ORE_T_Q4_K, 256, 0, "4 bits");
    check_network(path, ORE_T_Q8_0, 64, 0, "8 bits");
    check_network(path, ORE_T_F32, 64, 0, "single precision");
    check_arguments(path);
    check_stops(path);
    check_memory(path);
    check_damage(path);
    check_voice_lock(path);
    remove(path);
    if (failures == 0) printf("ok: the second network\n");
    return failures == 0 ? 0 : 1;
}
