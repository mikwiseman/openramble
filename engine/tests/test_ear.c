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
static long refuse_at = -1, asked;
static int refused(void) { return asked++ == refuse_at; }
static void * test_alloc(size_t n) { return refused() ? NULL : ore_alloc(n); }
static void * test_calloc(size_t a, size_t b) { return refused() ? NULL : calloc(a, b); }
static void * test_realloc(void * p, size_t n) { return refused() ? NULL : realloc(p, n); }
static int test_reserve(ore_qact * a, int rows, int n, int block) {
    return refused() ? 0 : ore_qact_reserve(a, rows, n, block);
}
#define ore_alloc test_alloc
#define ore_qact_reserve test_reserve
#define calloc test_calloc
#define realloc test_realloc
#include "../src/ore_ear.c"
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
    char      name[32];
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
    char s[32];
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

// The words of a projection, by the definition.
static void words_by_definition(const network * w, const float * proj, int T, char * out) {
    const int      n = w->hidden, V1 = w->pieces + 1;
    const double * E = V(w, "e2e.embed", 0), * wx = V(w, "e2e.wx", 0), * wh = V(w, "e2e.wh", 0), * wb = V(w, "e2e.wb", 0);
    const double * pw = V(w, "e2e.pred.w", 0), * pb = V(w, "e2e.pred.b", 0), * ow = V(w, "e2e.out.w", 0), * ob = V(w, "e2e.out.b", 0);
    double         h[64] = { 0 }, c[64] = { 0 }, p[64];
    int            last = -1, here = 0;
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
        for (int v = 0; v < V1; ++v) {
            double s = ob[v];
            for (int i = 0; i < n; ++i) s += ow[v * n + i] * fmax(0.0, proj[t * n + i] + p[i]);
            if (s > top) top = s, best = v;
        }
        fresh = best != V1 - 1;
        if (fresh) {
            char         s[16];
            const char * q = piece_text(best, s);
            if (piece_type(best) == 2) q = "\xe2\x96\x81";
            if (piece_type(best) == 3) q = "";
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
                char text[4096];
                words_by_definition(w, e->proj, T, text);
                CHECK(strcmp(text, ore_ear_text(e)) == 0, "%s: other words than by the definition", what);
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

int main(int argc, char ** argv) {
    const char * path = argc > 1 ? argv[1] : "ear_selftest.gguf";
    check_network(path, ORE_T_F16, 64, 0, "half precision");
    check_network(path, ORE_T_F16, 64, 1, "other sizes");
    check_network(path, ORE_T_Q4_K, 256, 0, "4 bits");
    check_network(path, ORE_T_Q8_0, 64, 0, "8 bits");
    check_network(path, ORE_T_F32, 64, 0, "single precision");
    check_arguments(path);
    check_stops(path);
    check_memory(path);
    check_damage(path);
    remove(path);
    if (failures == 0) printf("ok: the second network\n");
    return failures == 0 ? 0 : 1;
}
